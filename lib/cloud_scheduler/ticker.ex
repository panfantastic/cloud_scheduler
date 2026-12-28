defmodule CloudScheduler.Ticker do
  @moduledoc """
  Runs `tick` every minute and, if `next` is given, also when that says so. The next one is
  booked only after the last one finishes, so two never overlap. One that takes over a
  minute is followed by the next straight away.

  The app has two: one for `CloudScheduler.Tick.look/0`, and one for
  `CloudScheduler.Tick.watch/0`, so that a region that is slow to answer doesn't delay a
  stop. A change, such as a new stop time, can bring the next one forward.
  """

  use GenServer

  require Logger

  alias CloudScheduler.{Clock, Inventory, Tick}

  def child_spec(opts),
    do: %{id: Keyword.get(opts, :id, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @doc "The two that the app has."
  def looking, do: {__MODULE__, id: :looking, tick: &Tick.look/0, next: &until_next_look/1}

  def watching, do: {__MODULE__, id: :watching, tick: &Tick.watch/0, start: &Tick.start/0}

  @impl true
  def init(opts) do
    Inventory.subscribe()

    state = %{
      interval: Keyword.get(opts, :interval, :timer.minutes(1)),
      # Changes come in bursts, and one look at them is enough.
      settle: Keyword.get(opts, :settle, :timer.seconds(1)),
      tick: Keyword.fetch!(opts, :tick),
      # Milliseconds to wait, given when the last one began, or nil.
      next: Keyword.get(opts, :next, fn _began -> nil end),
      began: nil,
      ticked: nil,
      wake: nil,
      wake_at: nil,
      changed?: false
    }

    {:ok, state, {:continue, Keyword.get(opts, :start, fn -> :ok end)}}
  end

  @impl true
  def handle_continue(start, state) do
    start.()
    {:noreply, tick(state)}
  end

  @impl true
  def handle_info({:wake, ref}, %{wake: ref} = state), do: {:noreply, tick(state)}

  # It was booked again meanwhile.
  def handle_info({:wake, _old}, state), do: {:noreply, state}

  def handle_info(:inventory_changed, %{changed?: true} = state), do: {:noreply, state}

  def handle_info(:inventory_changed, state) do
    Process.send_after(self(), :book, state.settle)
    {:noreply, %{state | changed?: true}}
  end

  def handle_info(:book, state), do: {:noreply, bring_forward(%{state | changed?: false})}

  defp tick(state) do
    state = %{state | began: Clock.now(), ticked: now()}
    state.tick.()
    book(state)
  end

  defp book(state) do
    left = wait(state.interval, elapsed(state))
    wake_in(state, Enum.min([left | List.wrap(next(state))]))
  end

  # Only ever sooner, so that many changes can't put the next look off for ever.
  defp bring_forward(state) do
    next = next(state)
    if next && now() + next < state.wake_at, do: wake_in(state, next), else: state
  end

  defp wake_in(state, wait) do
    ref = make_ref()
    Process.send_after(self(), {:wake, ref}, wait)
    %{state | wake: ref, wake_at: now() + wait}
  end

  defp elapsed(state), do: now() - state.ticked
  defp now, do: System.monotonic_time(:millisecond)

  # The ones a minute apart go on without it.
  defp next(state) do
    state.next.(state.began)
  catch
    kind, reason ->
      Logger.error("Can't tell what is due: " <> Exception.format(kind, reason, __STACKTRACE__))
      nil
  end

  @doc false
  def wait(interval, elapsed), do: max(interval - elapsed, 0)

  @doc false
  # A millisecond more than is left, so that it is due by then.
  def until_next_look(looked_at) do
    now = Clock.now()
    at = Tick.next_look(looked_at, now)
    if at, do: max(DateTime.diff(at, now, :millisecond), 0) + 1
  end
end
