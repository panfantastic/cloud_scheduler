defmodule CloudScheduler.Scheduling.SchedulesTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Scheduling, Tick}

  @moduletag :capture_log

  setup do
    account()
    cloud_instance("i-1")
    Tick.start()
    {:ok, user: user()}
  end

  defp schedules(id), do: Scheduling.list_schedules!(seen(id).id)

  test "a due schedule starts the instance, with the stop counted from the scheduled time" do
    schedule = schedule("i-1", run_minutes: 120)
    tick_until("08:59")
    assert runs("i-1") == []
    # The tick is late.
    at("09:00")
    FakeClock.advance(second: 40)
    Tick.run()

    assert %{origin: :cron, status: :running, last_touched_by: nil} = run = open_run("i-1")
    assert run.schedule_id == schedule.id
    assert run.started_at == utc("09:00")
    assert run.stop_at == utc("11:00")
    assert [%{action: :start, source: :cron, requested_by: nil}] = run.power_actions
    tick_until("11:05")
    assert length(sent(:start)) == 1
    assert length(sent(:stop)) == 1
    assert [%{end_reason: :scheduled_stop}] = runs("i-1")
  end

  test "S6 schedule during ∞: the run stays ∞ and there is no second one", %{user: user} do
    schedule("i-1")
    Scheduling.start_run!(seen("i-1").id, %{stop_mode: :indefinite}, actor: user)
    tick_until("09:05")
    assert [%{status: :running, stop_mode: :indefinite, stop_at: nil}] = runs("i-1")
    # It did fire, and changed nothing.
    assert [%{last_fired_for: fired_for}] = schedules("i-1")
    assert fired_for == utc("09:00")
  end

  test "S7 latest stop wins: a run is lengthened by a schedule but never shortened", ctx do
    schedule("i-1")
    Scheduling.start_run!(seen("i-1").id, %{stop_at: utc("18:00")}, actor: ctx.user)
    tick_until("09:05")
    assert [%{stop_at: stop_at} = run] = runs("i-1")
    assert stop_at == utc("18:00")
    assert [%{action: :start}] = run.power_actions

    Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: utc("10:30")}, actor: ctx.user)
    schedule("i-1", cron: "0 10 * * *")
    tick_until("10:05")
    assert [%{stop_at: stop_at, last_touched_by: %{email: "sam@example.com"}}] = runs("i-1")
    assert stop_at == utc("13:00")
  end

  test "a schedule due just as a run stops keeps the instance on", %{user: user} do
    schedule("i-1")
    Scheduling.start_run!(seen("i-1").id, %{stop_at: utc("09:00")}, actor: user)
    tick_until("09:05")
    assert sent(:stop) == []
    assert [%{stop_at: stop_at}] = runs("i-1")
    assert stop_at == utc("12:00")
  end

  test "a schedule due while the instance is stopping starts it afterwards", %{user: user} do
    schedule("i-1")
    id = seen("i-1").id
    Scheduling.start_run!(id, %{}, actor: user)
    tick_until("08:58")
    FakeProvider.lag(:stop, :never)
    Scheduling.stop_run!(id, actor: user)

    # AWS hasn't reacted to the stop yet, then takes a few minutes over it.
    tick_until("09:01")
    FakeProvider.change_instance("i-1", state: :stopping)
    tick_until("09:04")
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("09:06")

    assert [%{end_reason: :user_stop}, %{origin: :cron, status: :running} = run] = runs("i-1")
    assert run.started_at == utc("09:00")
    assert run.stop_at == utc("12:00")
    assert length(sent(:start)) == 2
  end

  test "a schedule starts an instance that was stopped outside the app unnoticed", ctx do
    schedule("i-1")
    Scheduling.start_run!(seen("i-1").id, %{}, actor: ctx.user)
    tick_until("08:59")
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("09:01")
    assert [%{end_reason: :external_stop}, %{origin: :cron, status: :running}] = runs("i-1")
  end

  test "a schedule sets a run going again whose stop had failed", %{user: user} do
    schedule("i-1")
    Scheduling.start_run!(seen("i-1").id, %{stop_at: utc("08:10")}, actor: user)
    FakeProvider.fail([call: :stop], "Unavailable")
    tick_until("08:30")
    assert %{status: :stop_failed} = open_run("i-1")
    FakeProvider.recover()
    tick_until("09:01")
    assert %{status: :running, stop_at: stop_at} = open_run("i-1")
    assert stop_at == utc("12:00")
    assert seen("i-1").power_error == nil
  end

  test "S14 clock changes: it fires at 09:00 local time, once, on both sides" do
    for {before, due} <- [
          {~U[2026-03-28 20:00:00Z], ~U[2026-03-29 08:00:00Z]},
          {~U[2026-10-24 20:00:00Z], ~U[2026-10-25 09:00:00Z]}
        ] do
      FakeClock.set(before)
      Tick.run()
      schedule = schedule("i-1", timezone: "Europe/London", run_minutes: 60)
      starts = length(sent(:start))
      FakeClock.set(DateTime.add(due, -1, :minute))
      Tick.run()
      assert length(sent(:start)) == starts

      for _ <- 1..90 do
        FakeClock.advance(minute: 1)
        Tick.run()
      end

      assert length(sent(:start)) == starts + 1
      assert DateTime.compare(List.last(runs("i-1")).started_at, due) == :eq
      Scheduling.delete_schedule!(schedule)
    end
  end

  test "after downtime only the latest missed start is made up, with its own stop time" do
    schedule("i-1", cron: "0 9,10,11 * * *", run_minutes: 90)
    at("11:30")
    Tick.start()
    Tick.run()
    tick_until("11:35")
    assert [%{started_at: started_at, stop_at: stop_at}] = runs("i-1")
    assert started_at == utc("11:00")
    assert stop_at == utc("12:30")
  end

  test "after downtime a start whose stop time has passed too is skipped" do
    schedule("i-1", run_minutes: 60)
    at("10:00")
    Tick.start()
    tick_until("10:05")
    assert runs("i-1") == []
  end

  test "times before a schedule was made or edited are never made up", %{user: user} do
    at("09:30")
    schedule = schedule("i-1")
    tick_until("09:35")
    assert runs("i-1") == []

    # 09:33 has passed by the time it is chosen.
    Scheduling.update_schedule!(schedule, %{cron: "33 9 * * *"}, actor: user)
    tick_until("09:40")
    assert runs("i-1") == []
  end

  test "times while the instance is unmanaged are skipped, and the schedule stays" do
    schedule("i-1")
    FakeProvider.change_instance("i-1", tags: %{"InstanceScheduler" => "false"})
    event_arrives("i-1", kind: :tag_change)
    tick_until("09:10")
    FakeProvider.change_instance("i-1", tags: %{"InstanceScheduler" => "true"})
    event_arrives("i-1", kind: :tag_change)
    tick_until("09:20")
    assert runs("i-1") == []
    assert [_schedule] = schedules("i-1")
  end

  test "S15 scheduled and ad hoc: a start by hand leaves the schedule alone", %{user: user} do
    schedule = schedule("i-1", cron: "0 9 * * 1-5", timezone: "Europe/London")
    at("15:00")
    Tick.run()
    Scheduling.start_run!(seen("i-1").id, %{}, actor: user)
    assert open_run("i-1").stop_at == utc("18:00")

    assert [%{id: id, next_start_at: next}] =
             Scheduling.list_schedules!(seen("i-1").id, load: [:next_start_at])

    assert id == schedule.id
    assert next == ~U[2026-01-06 09:00:00.000000Z]

    tick_until("18:02")
    FakeClock.set(~U[2026-01-06 09:00:00Z])
    Tick.run()
    assert [%{origin: :one_off}, %{origin: :cron, status: :running}] = runs("i-1")
  end

  test "S24 off the schedule: nothing starts it, and it can be started by hand", ctx do
    schedule = schedule("i-1")
    Scheduling.delete_schedule!(schedule, actor: ctx.user)
    assert schedules("i-1") == []
    tick_until("09:05")
    assert sent(:start) == []
    Scheduling.start_run!(seen("i-1").id, %{}, actor: ctx.user)
    assert %{origin: :one_off, status: :running} = open_run("i-1")
  end

  test "deleting a schedule keeps the runs it started, and lets an open one finish" do
    schedule = schedule("i-1")
    tick_until("09:05")
    Scheduling.delete_schedule!(schedule)
    assert %{origin: :cron, schedule_id: nil} = open_run("i-1")
    tick_until("12:01")
    assert [%{end_reason: :scheduled_stop}] = runs("i-1")
  end

  test "an edit saved after the tick read the schedule wins", %{user: user} do
    schedule = schedule("i-1")
    at("09:00")
    Scheduling.update_schedule!(schedule, %{cron: "0 15 * * *"}, actor: user)
    assert {:error, _stale} = Scheduling.mark_fired(schedule, utc("09:00"))
  end

  test "mistakes are refused with a clear message" do
    for {attrs, text} <- [
          {[cron: "0 9 * *"], "five"},
          {[cron: "0 9 1 1 " <> String.duplicate("1,", 1000) <> "1"], "too long"},
          {[timezone: "Europe/Lndon"], "time zone"},
          {[run_minutes: 0], "1"}
        ] do
      error = assert_raise Ash.Error.Invalid, fn -> schedule("i-1", attrs) end
      assert Exception.message(error) =~ text
    end

    cloud_instance("i-spot", spot?: true)
    CloudScheduler.Inventory.Poller.poll_all()
    error = assert_raise Ash.Error.Invalid, fn -> schedule("i-spot") end
    assert Exception.message(error) =~ "can't start or stop this instance"
  end

  test "S21 dry run: a due schedule sends nothing" do
    put_setting(:power_actions, :dry_run)
    schedule("i-1")
    tick_until("09:10")
    assert sent(:start) == []
    assert [%{origin: :cron, end_reason: :dry_run}] = runs("i-1")
  end

  test "a scheduled start isn't lost while AWS can't be read", %{user: user} do
    schedule("i-1")
    Scheduling.start_run!(seen("i-1").id, %{stop_at: utc("10:00")}, actor: user)
    tick_until("08:58")
    FakeProvider.change_instance("i-1", state: :stopped)
    FakeProvider.fail([], "Throttling")
    tick_until("09:03")
    # Still believed to be on, so its stop is moved in the meantime.
    assert open_run("i-1").stop_at == utc("12:00")
    FakeProvider.recover()
    tick_until("09:05")

    assert [%{end_reason: :external_stop}, %{origin: :cron, status: :running} = run] =
             runs("i-1")

    assert run.stop_at == utc("12:00")
  end

  test "a schedule gives a start that is failing another 15 minutes" do
    schedule("i-1", cron: "50 8 * * *")
    schedule("i-1")
    FakeProvider.fail([call: :start], "InsufficientInstanceCapacity")
    tick_until("09:08")
    assert %{status: :starting} = open_run("i-1")
    FakeProvider.recover()
    tick_until("09:15")
    assert [%{status: :running, stop_at: stop_at}] = runs("i-1")
    assert stop_at == utc("12:00")
  end

  test "a schedule doesn't bring back the ∞ of a run that a user tried to stop", ctx do
    schedule("i-1")
    id = seen("i-1").id
    Scheduling.start_run!(id, %{stop_mode: :indefinite}, actor: ctx.user)
    FakeProvider.fail([call: :stop], "Unavailable")
    Scheduling.stop_run!(id, actor: ctx.user)
    tick_until("08:20")
    assert %{status: :stop_failed} = open_run("i-1")
    tick_until("09:01")
    assert %{status: :running, stop_mode: :at, stop_at: stop_at} = open_run("i-1")
    assert stop_at == utc("12:00")
  end

  test "a run that ends during a slow tick waits for the schedule due at that moment", ctx do
    schedule("i-1")
    Scheduling.start_run!(seen("i-1").id, %{stop_at: utc("09:00")}, actor: ctx.user)
    at("08:59")
    [poll, fire | rest] = Tick.steps()
    Tick.run([poll, fire])
    at("09:00")
    Tick.run(rest)
    assert sent(:stop) == []
    Tick.run()
    assert open_run("i-1").stop_at == utc("12:00")
  end

  test "S34 follow the schedule: the stop goes back to the scheduled end", %{user: user} do
    schedule("i-1")
    schedule("i-1", cron: "0 8 * * *", run_minutes: 90)
    id = seen("i-1").id
    tick_until("10:00")
    Scheduling.set_stop_time!(id, %{stop_at: utc("15:00")}, actor: user)
    assert Scheduling.follow_schedule!(id, actor: user).stop_at == utc("12:00")

    adjusts = Enum.filter(open_run("i-1").power_actions, &(&1.action == :adjust))
    assert [_, %{old_stop_at: old, new_stop_at: new, requested_by: %{email: _}}] = adjusts
    assert {old, new} == {utc("15:00"), utc("12:00")}

    Scheduling.set_stop_time!(id, %{stop_mode: :indefinite}, actor: user)
    tick_until("12:00")
    assert {:error, error} = Scheduling.follow_schedule(id, actor: user)
    assert Exception.message(error) =~ "No scheduled time is under way"
    assert open_run("i-1").stop_mode == :indefinite
  end

  test "S34 follow the schedule: refused while the instance is off", %{user: user} do
    schedule("i-1", cron: "0 7 * * *")
    assert {:error, error} = Scheduling.follow_schedule(seen("i-1").id, actor: user)
    assert Exception.message(error) =~ "isn't running"
  end

  defp once(time, attrs \\ []), do: schedule("i-1", [cron: nil, start_at: utc(time)] ++ attrs)

  test "S36 once: it starts once, stops, and is gone afterwards", %{user: user} do
    once("09:00", run_minutes: 120)

    assert [%{next_start_at: next, description: "Monday 5 January, 09:00 to 11:00"}] =
             Scheduling.list_schedules!(seen("i-1").id, load: [:next_start_at, :description])

    assert next == utc("09:00")
    tick_until("09:30")
    assert %{origin: :cron, started_at: started_at, stop_at: stop_at} = open_run("i-1")
    assert {started_at, stop_at} == {utc("09:00"), utc("11:00")}

    # Until its time is over, a run can go back to it.
    Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: utc("10:00")}, actor: user)
    assert Scheduling.follow_schedule!(seen("i-1").id, actor: user).stop_at == utc("11:00")

    assert [%{next_start_at: nil}] =
             Scheduling.list_schedules!(seen("i-1").id, load: :next_start_at)

    tick_until("11:05")
    assert schedules("i-1") == []
    assert [%{origin: :cron, end_reason: :scheduled_stop}] = runs("i-1")
    FakeClock.set(~U[2026-01-06 09:00:00Z])
    Tick.run()
    assert length(sent(:start)) == 1
  end

  test "S36 once: after downtime it starts only if its stop is still ahead" do
    once("09:00", run_minutes: 60)
    once("11:00", run_minutes: 60)
    at("11:30")
    Tick.start()
    tick_until("11:35")
    assert [%{started_at: started_at, stop_at: stop_at}] = runs("i-1")
    assert {started_at, stop_at} == {utc("11:00"), utc("12:00")}
    assert [%{start_at: left}] = schedules("i-1")
    assert left == utc("11:00")
  end

  test "S36 once: the open run keeps the later stop, and an edit made meanwhile stays", ctx do
    schedule = once("09:00")
    Scheduling.start_run!(seen("i-1").id, %{stop_mode: :indefinite}, actor: ctx.user)
    tick_until("09:05")
    assert [%{stop_mode: :indefinite}] = runs("i-1")

    Scheduling.update_schedule!(schedule, %{start_at: utc("14:00")}, actor: ctx.user)
    assert {:error, _stale} = Scheduling.expire_schedule(schedule, schedule.last_fired_for)
    tick_until("12:05")
    assert [%{start_at: start_at}] = schedules("i-1")
    assert start_at == utc("14:00")
  end

  test "S37 once, refused: in the past, both kinds or neither", %{user: user} do
    for {attrs, text} <- [
          {[cron: nil, start_at: utc("07:00")], "has passed"},
          {[cron: nil, start_at: utc("08:00")], "has passed"},
          {[cron: nil, start_at: ~U[2199-01-01 00:00:00.000000Z]], "too far away"},
          {[cron: nil], "either"},
          {[start_at: utc("09:00")], "either"}
        ] do
      error = assert_raise Ash.Error.Invalid, fn -> schedule("i-1", attrs) end
      assert Exception.message(error) =~ text
    end

    assert schedules("i-1") == []

    # Changing the kind takes the place of what was there.
    schedule = schedule("i-1")
    once = Scheduling.update_schedule!(schedule, %{start_at: utc("10:00")}, actor: user)
    assert %{cron: nil} = once
    again = Scheduling.update_schedule!(once, %{cron: "0 9 * * *"}, actor: user)
    assert %{start_at: nil} = again

    # Both is wrong too when one of them is what it had already.
    both = %{cron: "0 9 * * *", start_at: utc("10:00")}
    assert {:error, error} = Scheduling.update_schedule(again, both, actor: user)
    assert Exception.message(error) =~ "either"
    once = Scheduling.update_schedule!(again, %{start_at: utc("10:00")}, actor: user)
    assert {:error, error} = Scheduling.update_schedule(once, both, actor: user)
    assert Exception.message(error) =~ "either"
    assert [%{cron: nil}] = schedules("i-1")
  end

  test "S16 any user edits: two at once can't save a mixture", %{user: user} do
    seen = schedule("i-1", cron: nil, start_at: utc("10:00"))
    Scheduling.update_schedule!(seen, %{cron: "0 9 * * *"}, actor: user)

    for attrs <- [%{start_at: utc("11:00")}, %{run_minutes: 30}],
        do: assert({:error, _stale} = Scheduling.update_schedule(seen, attrs, actor: user))

    assert [%{cron: "0 9 * * *", start_at: nil, run_minutes: 180}] = schedules("i-1")
  end

  test "once: described in its own time zone", %{user: _user} do
    for {start_at, zone, minutes, words} <- [
          {~U[2026-07-04 22:00:00.000000Z], "Europe/London", 180,
           "Saturday 4 July, 23:00 to 02:00 the next day"},
          {~U[2027-01-02 10:00:00.000000Z], "Etc/UTC", 1500,
           "Saturday 2 January 2027, 10:00 for 25 hours"},
          # The clocks go back during it.
          {~U[2026-10-24 23:30:00.000000Z], "Europe/London", 120,
           "Sunday 25 October, 00:30 to 01:30"}
        ] do
      attrs = [cron: nil, start_at: start_at, timezone: zone, run_minutes: minutes]
      assert Ash.load!(schedule("i-1", attrs), :description).description == words
    end
  end
end
