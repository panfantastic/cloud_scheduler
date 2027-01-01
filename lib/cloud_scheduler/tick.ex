defmodule CloudScheduler.Tick do
  @moduledoc """
  The work done every minute, in parts that don't wait for each other in the app: `watch/0`
  polls, `look/0` starts and stops what is due, and `warn/0` tells people about stops that are
  near. The last two also run in between, just when something is due.

  In the app each account does both by itself: see `CloudScheduler.AccountWorker`. Tests
  call them for every account, or `run/0`, which does all of it in order.
  """

  require Logger

  alias CloudScheduler.{Clock, Inventory, Operations, Scheduling}
  alias CloudScheduler.Inventory.{EventLog, Poller}
  alias CloudScheduler.Operations.Delivery
  alias CloudScheduler.Scheduling.{DueSchedules, DueStops, History, Warnings}

  # Seconds until the next look at what is still starting or stopping.
  @settling 10

  @type step :: {name :: atom(), (-> any())}

  # Fire comes before stop, so that a run which ends just as a schedule starts carries
  # on. Warn comes last, so that a slow Slack never delays a stop.
  # They share one time, so that a run which ends while a slow tick is under way
  # isn't stopped before a schedule due at that moment has been looked at.
  @spec steps(DateTime.t(), Inventory.scope()) :: [step()]
  def steps(now \\ Clock.now(), scope \\ :all) do
    [
      poll: fn -> Poller.poll_due(scope) end,
      fire: fn -> DueSchedules.run(now, scope) end,
      stop: fn -> DueStops.run(now, scope) end,
      send: fn -> Delivery.send_due(scope) end,
      tidy_events: &EventLog.tidy/0,
      tidy_history: &History.tidy/0,
      warn: fn -> Warnings.run(Clock.now(), scope) end
    ]
  end

  @doc "Done once, when the app starts: events may have been missed while it was off."
  @spec start(Inventory.scope()) :: :ok
  def start(scope \\ :all), do: run(poll_all: fn -> Poller.poll_all(scope) end)

  @doc "Starts and stops what is due, and checks on what is on its way."
  @spec look(Inventory.scope()) :: :ok
  def look(scope \\ :all),
    do: Clock.now() |> steps(scope) |> Keyword.take([:fire, :stop, :send]) |> run()

  @doc "Polls the regions that are due."
  @spec watch(Inventory.scope()) :: :ok
  def watch(scope \\ :all),
    do: Clock.now() |> steps(scope) |> Keyword.take([:poll]) |> run()

  @doc "Tells people about stops that are near, without waiting until Slack has answered."
  @spec warn(Inventory.scope()) :: :ok
  def warn(scope \\ :all), do: run(warn: fn -> Warnings.start(Clock.now(), scope) end)

  @doc "For every account at once, those that are off included."
  @spec tidy() :: :ok
  def tidy, do: steps() |> Keyword.take([:tidy_events, :tidy_history]) |> run()

  @doc """
  When `look/0` next has something to do, or nil. It last did at `looked_at`, so what came
  due since then is still to be done. The looks a minute apart find the rest.
  """
  @spec next_look(DateTime.t(), DateTime.t(), Inventory.scope()) :: DateTime.t() | nil
  def next_look(looked_at, now, scope \\ :all) do
    only = Inventory.only(scope)
    stop = Scheduling.next_run_to_stop!(looked_at, only)
    open = Operations.list_open_actions!(Inventory.only(scope, [:run]))

    # A stop from before that couldn't be begun is tried again.
    unsettled? =
      Scheduling.list_due_runs!(looked_at, only) != [] or
        Enum.any?(open, &(&1.status == :sent or &1.attempts == 0))

    [
      unsettled? && DateTime.add(now, @settling),
      stop && stop.stop_at,
      DueSchedules.next(looked_at, scope)
    ]
    |> Enum.filter(& &1)
    |> Enum.min(DateTime, fn -> nil end)
  end

  @doc "Runs every step. A step that fails is logged and doesn't hold up the next."
  @spec run([step()]) :: :ok
  def run(steps \\ steps()) do
    Enum.each(steps, fn {name, fun} ->
      try do
        fun.()
      catch
        kind, reason ->
          Logger.error(
            "Tick step #{name} failed: " <> Exception.format(kind, reason, __STACKTRACE__)
          )
      end
    end)
  end
end
