defmodule CloudScheduler.Scheduling.Occurrence do
  @moduledoc "When a schedule starts its instance, whichever kind it is."

  alias CloudScheduler.Scheduling.Cron

  @doc "The first time after `now`, or nil."
  def next(%{cron: nil, start_at: at}, now), do: if(DateTime.after?(at, now), do: at)

  def next(%{cron: cron, timezone: zone}, now),
    do: cron |> Cron.parse!() |> Cron.next(zone, now) |> precise()

  @doc "The last time that isn't after `now`, or nil."
  def latest(%{cron: nil, start_at: at}, now), do: if(not DateTime.after?(at, now), do: at)

  def latest(%{cron: cron, timezone: zone}, now),
    do: cron |> Cron.parse!() |> Cron.latest(zone, now) |> precise()

  @doc "When the run that starts at `start` stops."
  def stop(schedule, start), do: DateTime.shift(start, minute: schedule.run_minutes)

  @doc "Whether nothing is left of it: only so for one that starts once."
  def over?(%{cron: nil} = schedule, now),
    do: not DateTime.after?(stop(schedule, schedule.start_at), now)

  def over?(_repeating, _now), do: false

  # As the database keeps times.
  defp precise(nil), do: nil
  defp precise(time), do: %{time | microsecond: {0, 6}}

  @doc """
  In plain words and in its own time zone, such as "Weekdays, 09:00 to 12:00" or
  "Saturday 2 January, 10:00 to 14:00". The year shows only when it isn't this one.
  """
  def describe(%{cron: nil} = schedule, now) do
    %{start_at: start_at, timezone: zone} = schedule
    start = DateTime.shift_zone!(start_at, zone)
    year = if start.year == DateTime.shift_zone!(now, zone).year, do: "", else: " %Y"
    "#{Calendar.strftime(start, "%A %-d %B" <> year)}, #{span(schedule)}"
  end

  def describe(schedule, _now),
    do: Cron.describe(Cron.parse!(schedule.cron), schedule.run_minutes)

  @doc "The times of one that starts once, such as \"10:00 to 14:00\"."
  def span(%{start_at: start_at, timezone: zone} = schedule) do
    start = DateTime.shift_zone!(start_at, zone)
    stop = schedule |> stop(start_at) |> DateTime.shift_zone!(zone)

    cond do
      schedule.run_minutes >= 24 * 60 ->
        "#{clock(start)} for #{Cron.length_of(schedule.run_minutes)}"

      DateTime.to_date(start) == DateTime.to_date(stop) ->
        "#{clock(start)} to #{clock(stop)}"

      true ->
        "#{clock(start)} to #{clock(stop)} the next day"
    end
  end

  defp clock(time), do: Calendar.strftime(time, "%H:%M")
end
