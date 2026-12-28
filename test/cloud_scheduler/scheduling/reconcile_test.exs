defmodule CloudScheduler.Scheduling.ReconcileTest do
  use CloudScheduler.DataCase

  import ExUnit.CaptureLog

  alias CloudScheduler.{Scheduling, Tick}

  @moduletag :capture_log

  setup do
    account()
    {:ok, user: user()}
  end

  test "S2 outside start: it gets the default stop, counted from the event" do
    at("14:58")
    cloud_instance("i-1")
    Tick.start()
    FakeProvider.change_instance("i-1", state: :running)
    at("15:01")
    event_arrives("i-1", at: utc("15:00"))

    assert %{origin: :external, status: :running, last_touched_by: nil} = run = open_run("i-1")
    assert run.started_at == utc("15:00")
    assert run.stop_at == utc("18:00")
    tick_until("18:01")
    assert sent(:stop) == ["18:00"]
  end

  test "S4 not managed: unmanaged and uncontrollable instances never get a run" do
    cloud_instance("i-none", state: :running, tags: %{"InstanceScheduler" => nil})
    cloud_instance("i-false", state: :running, tags: %{"InstanceScheduler" => "false"})
    cloud_instance("i-spot", state: :running, spot?: true)
    Tick.start()
    tick_until("12:00")

    for id <- ["i-none", "i-false", "i-spot"], do: assert(runs(id) == [])
    assert sent(:stop) == []
  end

  test "S28 repeated and late events: no run is left open or recorded twice" do
    cloud_instance("i-1")
    Tick.start()

    # All of them after the instance has stopped again
    FakeProvider.change_instance("i-1", state: :stopped)
    for time <- ["08:02", "08:01", "08:02", "08:01"], do: event_arrives("i-1", at: utc(time))
    assert runs("i-1") == []

    # Some while it is on
    at("09:00")
    FakeProvider.change_instance("i-1", state: :running)
    event_arrives("i-1")
    event_arrives("i-1")
    at("09:10")
    FakeProvider.change_instance("i-1", state: :stopped)
    for time <- ["09:10", "09:00", "09:10"], do: event_arrives("i-1", at: utc(time))

    assert seen("i-1").observed_state == :stopped
    assert [%{status: :ended, end_reason: :external_stop}] = runs("i-1")
  end

  test "S28 repeated and late events: a very late one doesn't cause a stop at once" do
    cloud_instance("i-1")
    Tick.start()
    tick_until("13:00")
    FakeProvider.change_instance("i-1", state: :running)
    event_arrives("i-1", at: utc("08:00"))
    assert DateTime.diff(open_run("i-1").stop_at, FakeClock.now(), :minute) >= 170
  end

  test "S29 silence: a poll gives an instance started in AWS a 3-hour stop" do
    cloud_instance("i-1")
    Tick.start()
    FakeProvider.change_instance("i-1", state: :running)
    tick_until("08:06")
    assert runs("i-1") == []
    tick_until("08:07")
    assert open_run("i-1").stop_at == utc("11:07")
  end

  test "S12 failed poll: no run ends" do
    cloud_instance("i-1", state: :running)
    Tick.start()
    FakeProvider.fail([call: :list_instances], "Unavailable")
    tick_until("08:30")
    assert %{status: :running} = open_run("i-1")
  end

  test "a stop isn't sent again while AWS reports stopping" do
    cloud_instance("i-1", state: :running)
    Tick.start()
    tick_until("10:59")
    FakeProvider.lag(:stop, :never)
    tick_until("11:00")
    FakeProvider.change_instance("i-1", state: :stopping)
    tick_until("11:10")
    assert sent(:stop) == ["11:00"]
    FakeProvider.change_instance("i-1", state: :stopped)
    event_arrives("i-1")
    assert [%{end_reason: :scheduled_stop}] = runs("i-1")
  end

  test "S26 start never confirmed: it fails after 15 minutes, then heals", %{user: user} do
    cloud_instance("i-1")
    Tick.start()
    FakeProvider.lag(:start, :never)
    Scheduling.start_run!(seen("i-1").id, %{}, actor: user)

    tick_until("08:14")
    assert sent(:start) == ["08:00", "08:02", "08:06", "08:14"]
    assert %{status: :starting} = open_run("i-1")
    tick_until("08:15")
    assert [%{status: :failed, end_reason: :start_failed} = run] = runs("i-1")
    assert run.ended_at == utc("08:15")
    assert seen("i-1").power_error =~ "15 minutes. Try again, or contact support."
    tick_until("09:00")
    assert length(sent(:start)) == 4

    FakeProvider.change_instance("i-1", state: :running)
    event_arrives("i-1")
    assert seen("i-1").power_error == nil
    assert %{origin: :external, stop_at: stop_at} = open_run("i-1")
    assert stop_at == utc("12:00")
  end

  test "S45 starting and stopping: read each minute until they settle", %{user: user} do
    cloud_instance("i-1")
    Tick.start()
    FakeProvider.lag(:start, 1)
    Scheduling.start_run!(seen("i-1").id, %{}, actor: user)
    assert %{status: :starting} = open_run("i-1")
    tick_until("08:01")
    assert seen("i-1").observed_state == :running
    assert %{status: :running} = open_run("i-1")

    # Longer than the first retry, after which the next one is minutes away.
    FakeProvider.lag(:stop, 3)
    Scheduling.stop_run!(seen("i-1").id, actor: user)
    tick_until("08:03")
    assert %{status: :stopping} = open_run("i-1")
    tick_until("08:04")
    assert seen("i-1").observed_state == :stopped
    assert [%{status: :ended, end_reason: :user_stop}] = runs("i-1")
    assert sent(:start) == ["08:00"]
    assert sent(:stop) == ["08:01", "08:03"]
  end

  test "S21 dry run: nothing is sent, and the log shows what would have been", %{user: user} do
    put_setting(:power_actions, :dry_run)
    # Tests log only warnings otherwise.
    Logger.put_module_level(CloudScheduler.Operations.Delivery, :info)
    on_exit(fn -> Logger.delete_module_level(CloudScheduler.Operations.Delivery) end)
    cloud_instance("i-on", state: :running)
    cloud_instance("i-off")
    Tick.start()

    log =
      capture_log([level: :info], fn ->
        Scheduling.start_run!(seen("i-off").id, %{}, actor: user)
        tick_until("14:20")
      end)

    assert sent(:start) == [] and sent(:stop) == []
    assert log =~ "Dry run: would have sent a start to i-off"
    assert log =~ "Dry run: would have sent a stop to i-on"

    assert [%{status: :ended, end_reason: :dry_run, power_actions: [start]}] = runs("i-off")
    assert %{action: :start, status: :dry_run} = start

    # Left on, it gets a new run, and so a would-be stop about every 3 hours
    assert [first, second | _] = runs("i-on")
    assert %{end_reason: :dry_run, power_actions: [%{action: :stop, status: :dry_run}]} = first
    assert %{origin: :external} = second
    assert DateTime.diff(second.started_at, first.ended_at, :minute) in 0..7
  end

  test "S2 outside start: a new instance counts from its event too, unless that is old" do
    Tick.start()
    at("15:05")
    cloud_instance("i-new", state: :running)
    event_arrives("i-new", at: utc("15:00"))
    assert open_run("i-new").stop_at == utc("18:00")

    cloud_instance("i-late", state: :running)
    event_arrives("i-late", at: utc("09:00"))
    assert DateTime.after?(open_run("i-late").stop_at, utc("17:00"))
  end
end
