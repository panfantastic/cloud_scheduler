defmodule CloudScheduler.Tick do
  @moduledoc """
  The work done every minute, in order. `CloudScheduler.Ticker` runs it in the
  app. Tests call `run/0` themselves.
  """

  require Logger

  alias CloudScheduler.Clock
  alias CloudScheduler.Inventory.Poller
  alias CloudScheduler.Operations.Delivery
  alias CloudScheduler.Scheduling.{DueSchedules, DueStops, Warnings}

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
