defmodule CloudScheduler.Ticker do
  @moduledoc """
  Runs `tick` every minute and, if `next` is given, also when that says so. The next one is
  booked only after the last one finishes, so two never overlap. One that takes over a
  minute is followed by the next straight away.

  A change, such as a new stop time, can bring the next one forward.
  """

  use GenServer

  require Logger

  alias CloudScheduler.{Clock, Inventory, Tick}
  alias CloudScheduler.Scheduling.Warnings

  def child_spec(opts),
    do: %{id: Keyword.get(opts, :id, __MODULE__), start: {__MODULE__, :start_link, [opts]}}

  def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

  @impl true
  def init(opts) do
    # When it is stopped, it finishes what it is doing first, for as long as it may.
    Process.flag(:trap_exit, true)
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

  def handle_info({:EXIT, _task, _reason}, state), do: {:noreply, state}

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
  def until_next_look(looked_at, scope \\ :all) do
    now = Clock.now()
    until(Tick.next_look(looked_at, now, scope), now)
  end

  @doc false
  def until_next_warning(_looked_at, scope \\ :all) do
    now = Clock.now()
    until(Warnings.next(now, scope), now)
  end

  defp until(nil, _now), do: nil
  defp until(at, now), do: max(DateTime.diff(at, now, :millisecond), 0) + 1
end
