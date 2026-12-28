defmodule CloudScheduler.Inventory.EventListeners do
  @moduledoc """
  Keeps one `EventListener` for each queue of one account, or for each central queue. It
  looks again whenever an account changes,
  so that needs no restart. A listener ends by itself when its queue isn't wanted.
  """

  use GenServer

  require Logger

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.{EventListener, EventQueues}

  @again_after :timer.seconds(5)

  @doc "`of` is an account's ID, `:central`, or `:all`."
  def start_link(opts), do: GenServer.start_link(__MODULE__, Keyword.get(opts, :of, :all))

  @impl true
  def init(of) do
    # So that a listener that crashes is started again, and doesn't take the rest along.
    Process.flag(:trap_exit, true)
    Inventory.subscribe()
    {:ok, {of, %{}}, {:continue, :look}}
  end

  @impl true
  def handle_continue(:look, state), do: {:noreply, look(state)}

  @impl true
  def handle_info(:inventory_changed, state) do
    skip_repeats()
    {:noreply, look(state)}
  end

  def handle_info(:look, state), do: {:noreply, look(state)}

  def handle_info({:EXIT, pid, reason}, {of, listeners}) do
    listeners = Map.reject(listeners, fn {_key, listener} -> listener == pid end)

    # The queue may have been wanted again just as its listener ended.
    if reason == :normal do
      {:noreply, look({of, listeners})}
    else
      Process.send_after(self(), :look, @again_after)
      {:noreply, {of, listeners}}
    end
  end

  # `listeners` has the process for each queue.
  defp look({of, listeners}) do
    listeners =
      for queue <- EventQueues.all(),
          of in [:all, of(queue)],
          key = key(queue),
          not is_map_key(listeners, key),
          into: listeners do
        {:ok, pid} = EventListener.start_link(queue)
        {key, pid}
      end

    {of, listeners}
  catch
    # Those that listen already go on.
    kind, reason ->
      Logger.error(
        "Can't tell which queues to read: " <> Exception.format(kind, reason, __STACKTRACE__)
      )

      Process.send_after(self(), :look, @again_after)
      {of, listeners}
  end

  defp of(%{account: nil}), do: :central
  defp of(%{account: account}), do: account.id

  defp key(queue), do: {queue.arn, queue.account && queue.account.id}

  defp skip_repeats do
    receive do
      :inventory_changed -> skip_repeats()
    after
      0 -> :ok
    end
  end
end
