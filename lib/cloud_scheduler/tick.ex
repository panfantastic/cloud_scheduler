defmodule CloudScheduler.Tick do
  @moduledoc """
  The work done every minute, in two parts that don't wait for each other in the app:
  `watch/0` polls and warns, and `look/0` starts and stops what is due. `look/0` also runs
  in between, just when something is due. `CloudScheduler.Ticker` runs them.

  Tests call them, or `run/0`, which does all of it in order.
  """

  require Logger

  alias CloudScheduler.{Clock, Operations, Scheduling}
  alias CloudScheduler.Inventory.Poller
  alias CloudScheduler.Operations.Delivery
  alias CloudScheduler.Scheduling.{DueSchedules, DueStops, Warnings}

  # Seconds until the next look at what is still starting or stopping.
  @settling 10

  @type step :: {name :: atom(), (-> any())}

  # Fire comes before stop, so that a run which ends just as a schedule starts carries
  # on. Warn comes last, so that a slow Slack never delays a stop.
  # They share one time, so that a run which ends while a slow tick is under way
  # isn't stopped before a schedule due at that moment has been looked at.
  @spec steps(DateTime.t()) :: [step()]
  def steps(now \\ Clock.now()) do
    [
      poll: &Poller.poll_due/0,
      fire: fn -> DueSchedules.run(now) end,
      stop: fn -> DueStops.run(now) end,
      send: &Delivery.send_due/0,
      warn: fn -> Warnings.run(Clock.now()) end
    ]
  end

  @doc "Done once, when the app starts: events may have been missed while it was off."
  @spec start() :: :ok
  def start, do: run(poll_all: &Poller.poll_all/0)

  @doc "Starts and stops what is due, and checks on what is on its way."
  @spec look() :: :ok
  def look, do: Clock.now() |> steps() |> Keyword.take([:fire, :stop, :send]) |> run()

  @doc "Polls the regions that are due, and warns about stops that are near."
  @spec watch() :: :ok
  def watch, do: Clock.now() |> steps() |> Keyword.take([:poll, :warn]) |> run()

  @doc """
  When `look/0` next has something to do, or nil. It last did at `looked_at`, so what came
  due since then is still to be done. The looks a minute apart find the rest.
  """
  @spec next_look(DateTime.t(), DateTime.t()) :: DateTime.t() | nil
  def next_look(looked_at, now) do
    stop = Scheduling.next_run_to_stop!(looked_at)

    # A stop from before that couldn't be begun is tried again.
    unsettled? =
      Scheduling.list_due_runs!(looked_at) != [] or
        Enum.any?(Operations.list_open_actions!(), &(&1.status == :sent or &1.attempts == 0))

    [
      unsettled? && DateTime.add(now, @settling),
      stop && stop.stop_at,
      DueSchedules.next(looked_at)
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
