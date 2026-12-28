defmodule CloudScheduler.Inventory.EventListeners do
  @moduledoc """
  Keeps one `EventListener` for each queue. It looks again whenever an account changes,
  so that needs no restart. A listener ends by itself when its queue isn't wanted.
  """

  use GenServer

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.{EventListener, EventQueues}

  @again_after :timer.seconds(5)

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    # So that a listener that crashes is started again, and doesn't take the rest along.
    Process.flag(:trap_exit, true)
    Inventory.subscribe()
    {:ok, %{}, {:continue, :look}}
  end

  @impl true
  def handle_continue(:look, listeners), do: {:noreply, look(listeners)}

  @impl true
  def handle_info(:inventory_changed, listeners) do
    skip_repeats()
    {:noreply, look(listeners)}
  end

  def handle_info(:look, listeners), do: {:noreply, look(listeners)}

  def handle_info({:EXIT, pid, reason}, listeners) do
    listeners = Map.reject(listeners, fn {_key, listener} -> listener == pid end)

    # The queue may have been wanted again just as its listener ended.
    if reason == :normal do
      {:noreply, look(listeners)}
    else
      Process.send_after(self(), :look, @again_after)
      {:noreply, listeners}
    end
  end

  # `listeners` has the process for each queue.
  defp look(listeners) do
    for queue <- EventQueues.all(),
        key = key(queue),
        not is_map_key(listeners, key),
        into: listeners do
      {:ok, pid} = EventListener.start_link(queue)
      {key, pid}
    end
  end

  defp key(queue), do: {queue.arn, queue.account && queue.account.id}

  defp skip_repeats do
    receive do
      :inventory_changed -> skip_repeats()
    after
      0 -> :ok
    end
  end
end
