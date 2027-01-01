defmodule CloudScheduler.Scheduling.FailingStopTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Scheduling, Tick}

  @moduletag :capture_log

  setup do
    account(specific_slack_channel: "ops")
    user = user()
    at("14:59")
    cloud_instance("i-1")
    Tick.start()
    at("15:00")
    Scheduling.start_run!(seen("i-1").id, %{}, actor: user)
    FakeProvider.fail([call: :stop], "UnauthorizedOperation: You are not authorized")
    tick_until("18:14")
    {:ok, user: user}
  end

  test "S20 stop keeps failing: retried at 2, 6 and 14 minutes, then an error", %{user: user} do
    assert sent(:stop) == ["18:00", "18:02", "18:06", "18:14"]
    assert %{status: :stopping} = open_run("i-1")
    assert seen("i-1").power_error == nil

    tick_until("18:15")
    assert %{status: :stop_failed} = open_run("i-1")
    assert seen("i-1").power_error =~ "UnauthorizedOperation"
    assert seen("i-1").power_error =~ ". Try again, or contact support."
    assert seen("i-1").power_error_at == utc("18:15")

    tick_until("19:30")
    assert length(sent(:stop)) == 4
    # Only the warning before the stop, and nothing about the failure.
    assert [%{at: warned_at}] = FakeNotifier.attempts()
    assert warned_at == utc("17:45")

    FakeProvider.recover()
    Scheduling.stop_run!(seen("i-1").id, actor: user)
    assert seen("i-1").power_error == nil
    tick_until("19:32")
    assert List.last(sent(:stop)) == "19:30"
    assert [%{status: :ended, end_reason: :user_stop}] = runs("i-1")
  end

  test "S20 stop keeps failing: extending clears the error and carries on", %{user: user} do
    tick_until("18:15")
    Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: utc("20:00")}, actor: user)
    assert %{status: :running} = open_run("i-1")
    assert seen("i-1").power_error == nil
    FakeProvider.recover()
    tick_until("20:02")
    assert List.last(sent(:stop)) == "20:00"
  end

  test "S20 stop keeps failing: a stop that shows up later is accepted" do
    tick_until("18:15")
    FakeProvider.change_instance("i-1", state: :stopped)
    event_arrives("i-1")
    assert [%{status: :ended, end_reason: :scheduled_stop}] = runs("i-1")
    assert seen("i-1").power_error == nil
  end
end
