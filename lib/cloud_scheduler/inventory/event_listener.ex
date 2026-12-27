defmodule CloudScheduler.Inventory.EventListener do
  @moduledoc "Listens to one queue all the time. Tests call `Events.handle_batch/1`."

  use Task, restart: :permanent

  require Logger

  alias CloudScheduler.Inventory.Events

  def child_spec(queue), do: Supervisor.child_spec(super(queue), id: {__MODULE__, queue})
  def start_link(queue), do: Task.start_link(__MODULE__, :listen, [queue])

  def listen(queue) do
    case Events.handle_batch(queue) do
      # The queue itself waits for events, so this pause only matters if it can't.
      {:ok, 0} -> Process.sleep(:timer.seconds(1))
      {:ok, _count} -> :ok
      {:error, error} -> wait_after(queue, error)
    end

    listen(queue)
  end

  defp wait_after(queue, error) do
    Logger.error("Can't read the event queue #{queue}: #{error}. Polling carries on.")
    Process.sleep(:timer.seconds(30))
  end
end
