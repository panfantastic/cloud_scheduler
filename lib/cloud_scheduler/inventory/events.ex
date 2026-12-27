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
      Enum.each(events, fn event ->
        if handle(event) == :ok, do: EventSource.delete_event(queue, event)
      end)

      {:ok, length(events)}
    end
  end

  defp handle(event) do
    account = Inventory.get_account_by_ref!(event.account_ref)

    if account && event.region in account.regions do
      look(account, event)
    else
      Logger.info("Ignored an event from #{event.account_ref} #{event.region}")
      :ok
    end
  end

  defp look(account, event) do
    read_at = Clock.now()
    instance = %{external_id: event.instance_id, region: event.region, account: account}

    case Provider.get_instance(instance) do
      {:ok, info} ->
        :ok = Observer.instance_read(account, info, read_at, event.at)
        heard(account, event)

      {:error, :not_found} ->
        :ok = Observer.instance_missing(account, event.region, event.instance_id, read_at)
        heard(account, event)

      {:error, error} ->
        Logger.warning("Can't read #{event.instance_id} in #{account.name}: #{error}")
        Inventory.record_error!(account.id, event.region, to_string(error))
        Inventory.broadcast_change()
        :error
    end
  end

  defp heard(account, event) do
    Inventory.record_event!(account.id, event.region, Clock.now())

    # A start may have been waiting for the instance to finish stopping.
    if instance = Inventory.get_instance_by_external_id!(account.id, event.instance_id) do
      Delivery.send_due_for(instance.id)
    end

    Inventory.broadcast_change()
  end
end
