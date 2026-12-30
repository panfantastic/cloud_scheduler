defmodule CloudScheduler.Inventory.Events do
  @moduledoc """
  Handles the events on a queue. An event only says where to look: the instance
  is read from its cloud, so repeated and late events do no harm.
  """

  require Logger

  alias CloudScheduler.{Clock, EventSource, Inventory, Metrics, Provider}
  alias CloudScheduler.Inventory.{EventLog, Observer}
  alias CloudScheduler.Operations.Delivery

  @doc """
  Receives and handles one batch. Returns how many events there were. An event
  whose instance couldn't be read stays on the queue, to be delivered again.
  """
  def handle_batch(queue) do
    with {:ok, events} <- EventSource.receive_events(queue) do
      case for event <- events, {:error, error} <- [take(queue, event)], do: error do
        [] -> {:ok, length(events)}
        [error | _] -> {:error, "Can't delete from it: #{error}"}
      end
    end
  end

  # A message whose account or instance id can't be a real one would otherwise raise and
  # abort the whole batch, and an undeleted message comes back for ever: one bad message
  # from anyone who can write to the queue would stop every event. So drop it and carry on.
  # Anything else (a database blip, say) is left on the queue to try again.
  defp take(queue, event) do
    do_take(queue, event)
  rescue
    error in Ash.Error.Invalid ->
      Logger.warning(
        "Dropped an unusable message on #{queue.arn}: #{Exception.message(error)}. " <>
          "It can't be about a real instance, so it is not tried again."
      )

      Metrics.count(:events_total, [queue.account && queue.account.account_ref, :dropped])
      EventSource.delete_event(queue, event)
  end

  defp do_take(queue, event) do
    {account, outcome, note} = handle(queue, event)

    # One that couldn't be read stays, to be delivered again.
    deleted = if outcome == :failed, do: :kept, else: EventSource.delete_event(queue, event)

    # An event that can't be deleted comes back again and again. That is no news about
    # the region, so it doesn't count as having heard from it.
    if outcome == :read and deleted == :ok,
      do: Inventory.record_event!(account.id, event.region, Clock.now())

    {outcome, note} = with_delete({outcome, note}, deleted)
    Metrics.count(:events_total, [account && account.account_ref, outcome])

    if outcome == :read and event.at,
      do: Metrics.took(:event_delay_seconds, nil, DateTime.diff(Clock.now(), event.at))

    if account do
      EventLog.record(account, event, outcome, note)
      Inventory.broadcast_change()
    end

    deleted
  end

  defp with_delete({_outcome, note}, {:error, error}) do
    {:failed,
     note <>
       " It couldn't be deleted from the queue, so it comes again: #{sentence(error)} " <>
       "Check that the role may delete messages."}
  end

  defp with_delete(result, _deleted), do: result

  # Each returns the account whose log it goes in, if there is one, what the app did, and
  # that in words.

  defp handle(queue, %{kind: :other} = event) do
    Logger.warning("Dropped a message on #{queue.arn} that isn't about an instance")
    {account_of(queue, event), :ignored, "Ignored. It isn't about an instance."}
  end

  # Whoever can write to an account's queue has no say about another account.
  defp handle(%{account: %{account_ref: ref} = account, arn: arn}, %{account_ref: other})
       when other != ref do
    Logger.warning("Ignored an event about #{other} on #{arn}")
    {account, :ignored, "Ignored. It is about another account, #{other}."}
  end

  defp handle(queue, event) do
    account = account_of(queue, event)

    if account && event.region in account.regions do
      look(account, event)
    else
      Logger.info("Ignored an event from #{event.account_ref} #{event.region}")

      {account, :ignored,
       "Ignored. #{event.region} isn't one of the account's regions here. " <>
         "Add it on the Edit page if the app should look after it."}
    end
  end

  # As it is now. One that is switched off has no log either, because the app does
  # nothing there.
  defp account_of(%{account: %{account_ref: ref}}, _event), do: account_that_is_on(ref)
  defp account_of(_central, %{account_ref: nil}), do: nil
  defp account_of(_central, %{account_ref: ref}), do: account_that_is_on(ref)

  defp account_that_is_on(ref) do
    account = Inventory.get_account_by_ref!(ref)
    if account && account.status == :on, do: account
  end

  defp look(account, event) do
    read_at = Clock.now()
    instance = %{external_id: event.instance_id, region: event.region, account: account}

    case Provider.get_instance(instance) do
      {:ok, info} ->
        :ok = Observer.instance_read(account, info, read_at, event.at)
        send_waiting(account, event)
        {account, :read, "AWS said that it was #{info.state |> to_string() |> words()}."}

      {:error, :not_found} ->
        :ok = Observer.instance_missing(account, event.region, event.instance_id, read_at)
        send_waiting(account, event)
        {account, :read, "AWS said that it doesn't exist any more."}

      {:error, error} ->
        Logger.warning("Can't read #{event.instance_id} in #{account.name}: #{error}")
        Inventory.record_error!(account.id, event.region, to_string(error))

        {account, :failed,
         "The app couldn't read the instance: #{sentence(error)} " <>
           "The event stays in the queue, and is tried again when it comes back."}
    end
  end

  # A start may have been waiting for the instance to finish stopping.
  defp send_waiting(account, event) do
    if instance = Inventory.get_instance_by_external_id!(account.id, event.instance_id),
      do: Delivery.send_due_for(instance.id)

    Inventory.broadcast_change()
  end

  defp words("pending"), do: "starting"
  defp words(state), do: String.replace(state, "_", " ")

  defp sentence(error), do: String.trim_trailing(to_string(error), ".") <> "."
end
