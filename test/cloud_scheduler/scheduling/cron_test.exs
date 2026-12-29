defmodule CloudScheduler.Scheduling.CronTest do
  use ExUnit.Case, async: true

  alias CloudScheduler.Scheduling.Cron

  defp next(cron, zone, after_time), do: Cron.next(Cron.parse!(cron), zone, after_time)
  defp latest(cron, zone, now), do: Cron.latest(Cron.parse!(cron), zone, now)

  test "S14 clock changes: the same local time, before and after each change" do
    london = "Europe/London"
    assert next("0 9 * * *", london, ~U[2026-03-28 12:00:00Z]) == ~U[2026-03-29 08:00:00Z]
    assert next("0 9 * * *", london, ~U[2026-03-27 12:00:00Z]) == ~U[2026-03-28 09:00:00Z]
    assert next("0 9 * * *", london, ~U[2026-10-24 12:00:00Z]) == ~U[2026-10-25 09:00:00Z]
    assert next("0 9 * * *", london, ~U[2026-10-23 12:00:00Z]) == ~U[2026-10-24 08:00:00Z]
  end

  test "S14 clock changes: a skipped local time is the first valid minute after the gap" do
    # In London, 01:00 to 02:00 doesn't exist on 29 March 2026.
    for now <- [~U[2026-03-29 01:00:00Z], ~U[2026-03-29 05:00:00Z]] do
      assert latest("30 1 * * *", "Europe/London", now) == ~U[2026-03-29 01:00:00Z]
    end

    assert latest("30 1 * * *", "Europe/London", ~U[2026-03-29 00:59:00Z]) ==
             ~U[2026-03-28 01:30:00Z]

    assert next("30 1 * * *", "Europe/London", ~U[2026-03-28 12:00:00Z]) ==
             ~U[2026-03-29 01:00:00Z]

    assert next("30 1 * * *", "Europe/London", ~U[2026-03-29 01:00:00Z]) ==
             ~U[2026-03-30 00:30:00Z]
  end

  test "S14 clock changes: a repeated local time counts once, the first time" do
    # In London, 01:00 to 02:00 happens twice on 25 October 2026.
    first = ~U[2026-10-25 00:30:00Z]

    for now <- [first, ~U[2026-10-25 01:10:00Z], ~U[2026-10-25 01:30:00Z]] do
      assert latest("30 1 * * *", "Europe/London", now) == first
      assert next("30 1 * * *", "Europe/London", now) == ~U[2026-10-26 01:30:00Z]
    end

    assert latest("30 1 * * *", "Europe/London", ~U[2026-10-25 00:29:00Z]) ==
             ~U[2026-10-24 00:30:00Z]
  end

  test "a day of the month and a weekday mean either, as in a system crontab" do
    # 13 January 2026 is a Tuesday.
    times = Stream.iterate(~U[2026-01-05 00:00:00Z], &next("0 9 13 * 5", "Etc/UTC", &1))

    assert times |> Enum.slice(1, 3) |> Enum.map(&DateTime.to_date/1) ==
             [~D[2026-01-09], ~D[2026-01-13], ~D[2026-01-16]]
  end

  test "only five fields of ordinary cron are accepted" do
    for good <- ["0 9 * * 1-5", "*/15 8-18 * * MON,wed", " 0  9 1 jan * ", "0 9 * * 7"],
        do: assert({:ok, _} = Cron.parse(good))

    for bad <-
          ["", "0 9 * *", "0 9 * * * *", "@daily", "@reboot", "0 9 L * *", "0 9 * * 1#2"] ++
            ["60 9 * * *", "0 9 15W * *", "nine", "0 9 31 2 *", "*/0 9 * * *"] do
      assert {:error, message} = Cron.parse(bad)
      assert is_binary(message)
    end
  end

  test "schedules are put in plain words" do
    words = fn cron, minutes -> Cron.describe(Cron.parse!(cron), minutes) end
    assert words.("0 9 * * 1-5", 180) == "Weekdays, 09:00 to 12:00"
    assert words.("30 18 * * *", 60) == "Every day, 18:30 to 19:30"
    assert words.("0 9 * * SAT,SUN", 90) == "Weekends, 09:00 to 10:30"
    assert words.("0 9 * * 1,3", 180) == "Mon, Wed, 09:00 to 12:00"
    assert words.("0 22 * * 0", 180) == "Sun, 22:00 to 01:00 the next day"
    assert words.("0 9 * * *", 3000) == "Every day, 09:00 for 50 hours"
    assert words.("0 9 1 * *", 45) == "At cron times 0 9 1 * * for 45 minutes"
    assert words.("*/30 9 * * *", 60) == "At cron times */30 9 * * * for 1 hour"
  end

  test "steps count from a field's first value, as in a system crontab" do
    days = fn cron, from, count ->
      from
      |> Stream.iterate(&next(cron, "Etc/UTC", &1))
      |> Enum.slice(1, count)
      |> Enum.map(&Calendar.strftime(&1, "%d %b"))
    end

    # 4 January 2026 is a Sunday.
    assert days.("0 9 */2 * *", ~U[2026-01-01 00:00:00Z], 3) == ["01 Jan", "03 Jan", "05 Jan"]
    assert days.("0 9 1 */3 *", ~U[2026-01-01 00:00:00Z], 3) == ["01 Jan", "01 Apr", "01 Jul"]

    for weekdays <- ["*/2", "0-6/2", "SUN,2,THU,6", "7,2,4,6"] do
      assert days.("0 9 * * #{weekdays}", ~U[2026-01-04 00:00:00Z], 4) ==
               ["04 Jan", "06 Jan", "08 Jan", "10 Jan"]
    end

    assert {:error, _} = Cron.parse("0 9 * * 5-1")
    assert Cron.describe(Cron.parse!("0 9 * * MON-FRI"), 60) == "Weekdays, 09:00 to 10:00"
  end

  test "S14 clock changes: found after downtime where clocks go back two hours" do
    assert latest("30 2 * * *", "Antarctica/Troll", ~U[2026-10-25 01:10:00Z]) ==
             ~U[2026-10-25 00:30:00Z]
  end

  test "S38 two views: weekdays with a time, and the line for them" do
    for {line, days, time} <- [
          {"0 9 * * 1-5", ~w(Mon Tue Wed Thu Fri), ~T[09:00:00]},
          {"30 18 * * *", ~w(Mon Tue Wed Thu Fri Sat Sun), ~T[18:30:00]},
          {"5 0 * * 6,0", ~w(Sat Sun), ~T[00:05:00]},
          {"0 9 * * 2", ~w(Tue), ~T[09:00:00]}
        ] do
      assert Cron.weekly(Cron.parse!(line)) == {days, time}
      assert Cron.line(Enum.reverse(days), time) == line
    end

    assert Cron.weekly(Cron.parse!("0 9 * * 7")) == {["Sun"], ~T[09:00:00]}

    for line <- ["0 9 1 * *", "0 9,10 * * *", "*/5 9 * * *", "0 9 * 6 *", "0 9 1 * 1"],
        do: assert(Cron.weekly(Cron.parse!(line)) == nil)
  end

  test "a very long cron line is refused at once, so it can't be used to burn CPU" do
    long = "0 9 1 1 " <> String.duplicate("1,", 500_000) <> "1"

    {microseconds, result} = :timer.tc(fn -> Cron.parse(long) end)
    assert {:error, message} = result
    assert message =~ "too long"
    # It must be rejected cheaply, not after expanding the whole field.
    assert microseconds < 50_000, "took #{div(microseconds, 1000)}ms to refuse an over-long line"

    assert_raise ArgumentError, fn -> Cron.parse!(long) end
  end
end
