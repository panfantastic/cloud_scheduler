defmodule CloudScheduler.Inventory.Events do
  @moduledoc """
  Handles the events on a queue. An event only says where to look: the instance
  is read from its cloud, so repeated and late events do no harm.
  """

  require Logger

  alias CloudScheduler.{Clock, EventSource, Inventory, Provider}
  alias CloudScheduler.Inventory.Observer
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

  # An event that can't be deleted comes back again and again. That is no news about
  # the region, so it doesn't count as having heard from it.
  defp take(queue, event) do
    with {:handled, account} <- handle(queue, event),
         :ok <- EventSource.delete_event(queue, event) do
      if account do
        Inventory.record_event!(account.id, event.region, Clock.now())
        Inventory.broadcast_change()
      end

      :ok
    end
  end

  # Whoever can write to an account's queue has no say about another account.
  defp handle(%{account: %{account_ref: ref}, arn: arn}, %{account_ref: other})
       when other != ref do
    Logger.warning("Ignored an event about #{other} on #{arn}")
    {:handled, nil}
  end

  defp handle(_queue, event) do
    account = Inventory.get_account_by_ref!(event.account_ref)

    if account && account.status == :on && event.region in account.regions do
      look(account, event)
    else
      Logger.info("Ignored an event from #{event.account_ref} #{event.region}")
      {:handled, nil}
    end
  end

  defp look(account, event) do
    read_at = Clock.now()
    instance = %{external_id: event.instance_id, region: event.region, account: account}

    case Provider.get_instance(instance) do
      {:ok, info} ->
        :ok = Observer.instance_read(account, info, read_at, event.at)
        looked(account, event)

      {:error, :not_found} ->
        :ok = Observer.instance_missing(account, event.region, event.instance_id, read_at)
        looked(account, event)

      {:error, error} ->
        Logger.warning("Can't read #{event.instance_id} in #{account.name}: #{error}")
        Inventory.record_error!(account.id, event.region, to_string(error))
        Inventory.broadcast_change()
        :unread
    end
  end

  defp looked(account, event) do
    # A start may have been waiting for the instance to finish stopping.
    if instance = Inventory.get_instance_by_external_id!(account.id, event.instance_id) do
      Delivery.send_due_for(instance.id)
    end

    Inventory.broadcast_change()
    {:handled, account}
  end
end
