defmodule CloudScheduler.Scheduling.HistoryTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Configuration, FakeClock, FakeProvider, Operations, Scheduling, Tick}
  alias CloudScheduler.Inventory.{AccountSwitch, Poller}

  @moduletag :capture_log

  setup do
    main = account()
    cloud_instance("i-1")
    cloud_instance("i-2")
    Poller.poll_all()
    {:ok, main: main}
  end

  # On for a few minutes, and off again.
  defp on_and_off(id) do
    Scheduling.start_run!(seen(id).id, %{minutes: 60}, actor: user())
    Tick.run()
    FakeProvider.change_instance(id, state: :running)
    Poller.poll_all()
    Scheduling.stop_run!(seen(id).id, actor: user())
    Tick.run()
    FakeProvider.change_instance(id, state: :stopped)
    Poller.poll_all()
  end

  test "S88 the history: a run goes with its actions, so many days after it ended", ctx do
    put_setting(:run_history_days, 2)
    on_and_off("i-1")
    assert [%{status: :ended}] = runs("i-1")
    assert Ash.count!(Operations.PowerAction) == 2

    FakeClock.advance(hour: 47)
    Tick.tidy()
    assert [_still] = runs("i-1")

    # An account that is off has no worker, and its history is tidied all the same.
    AccountSwitch.off(ctx.main)
    FakeClock.advance(hour: 2)
    Tick.tidy()
    assert runs("i-1") == []
    assert Ash.count!(Operations.PowerAction) == 0
  end

  test "S88 the history: a run that isn't over stays, however old it is" do
    put_setting(:run_history_days, 1)
    Scheduling.start_run!(seen("i-1").id, %{stop_mode: :indefinite}, actor: user())
    Tick.run()
    FakeProvider.change_instance("i-1", state: :running)
    Poller.poll_all()
    on_and_off("i-2")

    FakeClock.advance(day: 400)
    Tick.tidy()
    assert [%{status: :running, power_actions: [_start]}] = runs("i-1")
    assert runs("i-2") == []
  end

  test "S88 the history: a start that was given up on goes too" do
    put_setting(:run_history_days, 2)
    FakeProvider.fail([call: :start], "InsufficientInstanceCapacity")
    Scheduling.start_run!(seen("i-1").id, %{minutes: 60}, actor: user())

    for _minute <- 1..20 do
      Tick.run()
      FakeClock.advance(minute: 1)
    end

    assert [%{status: :failed}] = runs("i-1")
    FakeClock.advance(day: 3)
    Tick.tidy()
    assert runs("i-1") == []
  end

  test "S88 the history: changes of the settings stay for good" do
    for name <- Configuration.names(),
        do: put_setting(name, Application.fetch_env!(:cloud_scheduler, name))

    admin = user()
    put_setting(:account_admin_emails, [to_string(admin.email)])
    :ok = Configuration.change(%{default_run_minutes: "45"}, admin)
    FakeClock.advance(day: 400)
    Tick.tidy()
    assert [%{name: :default_run_minutes, value: "45"}] = Configuration.history()
  end

  test "S88 the history: the days count from the end of a run, not from its start" do
    put_setting(:run_history_days, 2)
    Scheduling.start_run!(seen("i-1").id, %{stop_mode: :indefinite}, actor: user())
    Tick.run()
    FakeProvider.change_instance("i-1", state: :running)
    Poller.poll_all()
    FakeClock.advance(day: 10)
    FakeProvider.change_instance("i-1", state: :stopped)
    Poller.poll_all()

    FakeClock.advance(day: 1)
    Tick.tidy()
    assert [%{end_reason: :external_stop}] = runs("i-1")
  end
end
