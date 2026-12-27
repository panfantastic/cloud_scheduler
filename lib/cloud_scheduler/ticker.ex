defmodule CloudScheduler.Ticker do
  @moduledoc """
  Runs `CloudScheduler.Tick` every minute. The next tick is booked only after the
  last one finishes, so two never overlap. One that takes over a minute is
  followed by the next straight away.
  """

  use GenServer

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    state = %{
      interval: Keyword.get(opts, :interval, :timer.minutes(1)),
      tick: Keyword.get(opts, :tick, &CloudScheduler.Tick.run/0)
    }

    {:ok, state, {:continue, Keyword.get(opts, :start, &CloudScheduler.Tick.start/0)}}
  end

  @impl true
  def handle_continue(start, state) do
    start.()
    tick(state)
  end

  @impl true
  def handle_info(:tick, state), do: tick(state)

  defp tick(state) do
    started = System.monotonic_time(:millisecond)
    state.tick.()
    elapsed = System.monotonic_time(:millisecond) - started
    Process.send_after(self(), :tick, wait(state.interval, elapsed))
    {:noreply, state}
  end

  @doc false
  def wait(interval, elapsed), do: max(interval - elapsed, 0)
end
