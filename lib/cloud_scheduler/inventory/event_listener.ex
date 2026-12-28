defmodule CloudScheduler.Inventory.EventListener do
  @moduledoc """
  Listens to one queue until nobody wants it read any more. `EventListeners` starts
  these. Tests call `turn/1`.
  """

  require Logger

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.{EventQueues, Events}

  def start_link(queue) do
    Task.start_link(fn ->
      # What was wrong before may be about a queue that had another name.
      if queue = EventQueues.current(queue), do: note(queue, nil)
      listen(queue)
    end)
  end

  defp listen(nil), do: :ok

  defp listen(queue) do
    case turn(queue) do
      :over ->
        :ok

      # The queue itself waits for events, so this pause only matters if it can't.
      {:ok, 0} ->
        Process.sleep(:timer.seconds(1))
        listen(queue)

      {:ok, _count} ->
        listen(queue)

      {:error, error} ->
        Logger.error("Can't read the event queue #{queue.arn}: #{error}. Polling carries on.")
        Process.sleep(:timer.seconds(30))
        listen(queue)
    end
  end

  @doc "Reads one batch, and notes on the account's region whether that worked."
  def turn(queue) do
    if queue = EventQueues.current(queue) do
      result = Events.handle_batch(queue)

      # Reading can take 20 seconds, and the account may have changed meanwhile.
      if queue = EventQueues.current(queue), do: note(queue, error(result))
      result
    else
      :over
    end
  end

  defp error({:ok, _count}), do: nil
  defp error({:error, error}), do: error

  defp note(%{account: nil}, _error), do: :ok

  defp note(%{account: account, region: region}, error) do
    status = Enum.find(account.region_statuses, &(&1.region == region)) || %{queue_error: nil}

    if status.queue_error != error do
      Inventory.record_queue_error!(account.id, region, error)
      Inventory.broadcast_change()
    end

    :ok
  end
end
