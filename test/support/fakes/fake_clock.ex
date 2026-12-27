defmodule CloudScheduler.FakeClock do
  @moduledoc "A clock that stands still until a test moves it."
  @behaviour CloudScheduler.Clock

  use Agent

  @start ~U[2026-01-05 08:00:00.000000Z]

  def start_link(_opts), do: Agent.start_link(fn -> @start end, name: __MODULE__)
  def reset, do: set(@start)

  @impl true
  def now, do: Agent.get(__MODULE__, & &1)

  def set(%DateTime{} = time) do
    # Database times have microseconds, so the clock's do too.
    {microseconds, _precision} = time.microsecond
    Agent.update(__MODULE__, fn _ -> %{time | microsecond: {microseconds, 6}} end)
  end

  @doc "Moves the clock, for example `advance(minute: 5)`. Returns the new time."
  def advance(duration) do
    Agent.get_and_update(__MODULE__, fn time ->
      time = DateTime.shift(time, duration)
      {time, time}
    end)
  end
end
