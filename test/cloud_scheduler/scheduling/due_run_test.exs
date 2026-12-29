defmodule CloudScheduler.Scheduling.DueRunTest do
  @moduledoc "What can happen to a run that a user started and that is due to stop at 18:00."
  use CloudScheduler.DataCase

  alias CloudScheduler.{Scheduling, Tick}

  setup do
    account()
    user = user()
    at("14:59")
    cloud_instance("i-1")
    Tick.start()
    at("15:00")
    Scheduling.start_run!(seen("i-1").id, %{}, actor: user)
    {:ok, user: user}
  end

  defp message({:error, error}), do: Exception.message(error)

  test "stops then, and not before" do
    assert %{status: :running, origin: :one_off, stop_mode: :at} = run = open_run("i-1")
    assert run.stop_at == utc("18:00")
    tick_until("17:59")
    assert sent(:stop) == []
    tick_until("18:05")
    assert sent(:stop) == ["18:00"]
    assert [%{status: :ended, end_reason: :scheduled_stop}] = runs("i-1")
  end

  test "S5 indefinite: no stop or warning is sent", %{user: user} do
    run = Scheduling.set_stop_time!(seen("i-1").id, %{stop_mode: :indefinite}, actor: user)
    assert %{stop_mode: :indefinite, stop_at: nil} = run
    tick_until("18:01")
    assert sent(:stop) == []
    assert FakeNotifier.attempts() == []
    assert %{status: :running, stop_mode: :indefinite} = open_run("i-1")
  end

  test "S8 shorten: it stops at the earlier time", %{user: user} do
    Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: utc("16:00")}, actor: user)
    tick_until("16:05")
    assert sent(:stop) == ["16:00"]
  end

  test "S74 take time off: counted from the stop, and never into the past", %{user: user} do
    id = seen("i-1").id
    assert Scheduling.extend_run!(id, -60, actor: user).stop_at == utc("17:00")

    for minutes <- [-120, -180],
        do: assert(message(Scheduling.extend_run(id, minutes, actor: user)) =~ "already passed")

    assert message(Scheduling.extend_run(id, 0, actor: user)) =~ "nothing to add or take off"
    assert open_run("i-1").stop_at == utc("17:00")

    Scheduling.set_stop_time!(id, %{stop_mode: :indefinite}, actor: user)
    assert message(Scheduling.extend_run(id, -60, actor: user)) =~ "no stop time"
    Scheduling.set_stop_time!(id, %{stop_at: utc("17:00")}, actor: user)
    tick_until("17:05")
    assert sent(:stop) == ["17:00"]
  end

  test "a stop more than a hundred years away is refused", %{user: user} do
    id = seen("i-1").id
    far = %{stop_at: ~U[9999-12-31 23:30:00.000000Z]}
    assert {:error, error} = Scheduling.start_run(id, far, actor: user)
    assert Exception.message(error) =~ "too far away"

    Scheduling.start_run!(id, %{stop_at: ~U[2125-12-01 00:00:00.000000Z]}, actor: user)
    assert {:error, _} = Scheduling.set_stop_time(id, far, actor: user)
    assert {:error, _} = Scheduling.extend_run(id, 60 * 24 * 365, actor: user)
    assert open_run("i-1").stop_at == ~U[2125-12-01 00:00:00.000000Z]
  end

  test "S9 time in the past: refused, and nothing changes", %{user: user} do
    before = open_run("i-1")

    for time <- ["14:00", "15:00"] do
      result = Scheduling.set_stop_time(seen("i-1").id, %{stop_at: utc(time)}, actor: user)
      assert message(result) =~ "has already passed"
    end

    assert open_run("i-1") == before
  end

  test "S10 late extension: one saved before the stop wins", %{user: user} do
    tick_until("17:59")
    at("18:00")
    run = Scheduling.extend_run!(seen("i-1").id, 60, actor: user)
    assert run.stop_at == utc("19:00")
    Tick.run()
    assert sent(:stop) == []
    tick_until("19:00")
    assert sent(:stop) == ["19:00"]
  end

  test "S10 late extension: one after the stop was sent is refused", %{user: user} do
    FakeProvider.lag(:stop, 3)
    tick_until("18:00")

    assert message(Scheduling.extend_run(seen("i-1").id, 60, actor: user)) =~
             "already been sent"

    result = Scheduling.set_stop_time(seen("i-1").id, %{stop_mode: :indefinite}, actor: user)
    assert message(result) =~ "already been sent"
    assert %{status: :stopping, stop_at: stop_at} = open_run("i-1")
    assert stop_at == utc("18:00")
  end

  test "every change to the stop time is kept in the history", %{user: user} do
    other = user("alex@example.com")
    Scheduling.extend_run!(seen("i-1").id, 60, actor: user)
    Scheduling.set_stop_time!(seen("i-1").id, %{stop_mode: :indefinite}, actor: other)

    run = open_run("i-1")
    assert run.last_touched_by.email == "alex@example.com"
    adjusts = Enum.filter(run.power_actions, &(&1.action == :adjust))
    assert [%{status: :done}, %{status: :done}] = adjusts
    assert Enum.map(adjusts, & &1.old_stop_at) == [utc("18:00"), utc("19:00")]
    assert Enum.map(adjusts, & &1.new_stop_at) == [utc("19:00"), nil]
    assert Enum.map(adjusts, & &1.new_stop_mode) == [:at, :indefinite]

    assert message(Scheduling.extend_run(seen("i-1").id, 60, actor: user)) =~ "no stop time"
  end

  test "S13 restart: a stop that is due is sent once" do
    at("18:20")
    Tick.start()
    Tick.run()
    Tick.run()
    assert sent(:stop) == ["18:20"]
  end

  test "S13 restart: a stop that was being sent is confirmed, not lost" do
    # The app died after noting the attempt: AWS never got it.
    FakeProvider.fail([call: :stop], :exit)
    tick_until("18:00")
    FakeProvider.recover()
    Tick.start()
    tick_until("18:02")
    assert sent(:stop) == ["18:00", "18:02"]
    assert %{end_reason: :scheduled_stop} = List.last(runs("i-1"))
  end

  test "S3 outside stop: the run ends and no stop is sent" do
    tick_until("15:59")
    at("16:00")
    FakeProvider.change_instance("i-1", state: :stopped)
    event_arrives("i-1")
    assert [%{status: :ended, end_reason: :external_stop, ended_at: ended}] = runs("i-1")
    assert ended == utc("16:00")
    tick_until("18:10")
    assert sent(:stop) == []
  end

  test "S23 taken off the scheduler: the run ends and no stop is sent" do
    tick_until("17:59")
    FakeProvider.change_instance("i-1", tags: %{"InstanceScheduler" => "false"})
    event_arrives("i-1", kind: :tag_change)
    assert [%{status: :ended, end_reason: :unmanaged}] = runs("i-1")
    tick_until("18:10")
    assert sent(:stop) == []
    assert listed() == []
  end

  test "S23 taken off the scheduler: noticed just before the stop, without an event" do
    # Polled at 17:56 or later, so only the check before sending can see this.
    tick_until("17:59")
    FakeProvider.change_instance("i-1", tags: %{})
    tick_until("18:00")
    assert [%{status: :ended, end_reason: :unmanaged}] = runs("i-1")
    assert sent(:stop) == []
  end

  test "an instance that is gone ends its run" do
    FakeProvider.remove_instance("i-1")
    event_arrives("i-1")
    assert [%{status: :ended, end_reason: :gone}] = runs("i-1")
  end

  test "S10 late extension: one saved after the tick found the run still wins", %{user: user} do
    at("18:00")
    assert [due] = Scheduling.list_due_runs!(utc("18:00"))
    Scheduling.extend_run!(seen("i-1").id, 60, actor: user)
    assert {:error, _stale} = Scheduling.begin_due_stop(due, utc("18:00"))
    assert %{status: :running, stop_at: stop_at} = open_run("i-1")
    assert stop_at == utc("19:00")
  end

  test "S3 outside stop: one first noticed when the stop is due isn't called the app's" do
    tick_until("17:59")
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("18:01")
    assert sent(:stop) == []
    assert [%{status: :ended, end_reason: :external_stop}] = runs("i-1")
  end
end
