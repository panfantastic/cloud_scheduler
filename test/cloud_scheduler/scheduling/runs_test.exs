defmodule CloudScheduler.Scheduling.RunsTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Scheduling, Tick}

  setup do
    account()
    {:ok, user: user()}
  end

  defp message({:error, error}), do: Exception.message(error)

  test "S11 start and stop now: one of each is sent, and the history names the user", ctx do
    cloud_instance("i-1")
    Tick.start()
    id = seen("i-1").id

    Scheduling.start_run!(id, %{}, actor: ctx.user)
    FakeClock.advance(minute: 5)
    Tick.run()
    Scheduling.stop_run!(id, actor: ctx.user)
    tick_until("08:40")

    assert length(sent(:start)) == 1 and length(sent(:stop)) == 1
    assert [%{status: :ended, end_reason: :user_stop} = run] = runs("i-1")
    assert run.last_touched_by.email == "sam@example.com"

    assert [{:start, :done, "sam@example.com"}, {:stop, :done, "sam@example.com"}] =
             for(a <- run.power_actions, do: {a.action, a.status, a.requested_by.email})

    assert message(Scheduling.stop_run(id, actor: ctx.user)) =~ "isn't running"
    assert message(Scheduling.extend_run(id, 60, actor: ctx.user)) =~ "isn't running"
  end

  test "a start can have another length, a chosen stop time, or none", %{user: user} do
    for id <- ["i-1", "i-2", "i-3"], do: cloud_instance(id)
    Tick.start()

    Scheduling.start_run!(seen("i-1").id, %{minutes: 45}, actor: user)
    Scheduling.start_run!(seen("i-2").id, %{stop_at: utc("20:00")}, actor: user)
    Scheduling.start_run!(seen("i-3").id, %{stop_mode: :indefinite}, actor: user)

    assert open_run("i-1").stop_at == utc("08:45")
    assert open_run("i-2").stop_at == utc("20:00")
    assert %{stop_mode: :indefinite, stop_at: nil} = open_run("i-3")

    for params <- [%{minutes: 0}, %{stop_at: utc("07:00")}, %{minutes: 5, stop_at: utc("20:00")}] do
      cloud_instance("i-4")
      CloudScheduler.Inventory.Poller.poll_all()
      assert {:error, _} = Scheduling.start_run(seen("i-4").id, params, actor: user)
      assert runs("i-4") == []
    end
  end

  test "the stop counts from the request, not from when AWS finishes", %{user: user} do
    cloud_instance("i-1")
    Tick.start()
    FakeProvider.lag(:start, 4)
    Scheduling.start_run!(seen("i-1").id, %{}, actor: user)
    assert %{status: :starting} = open_run("i-1")
    tick_until("08:07")
    assert %{status: :running, stop_at: stop_at} = open_run("i-1")
    assert stop_at == utc("11:00")
  end

  test "starting an instance that is on adjusts its run, and never shortens it by default", ctx do
    cloud_instance("i-1", state: :running)
    Tick.start()
    id = seen("i-1").id
    Scheduling.start_run!(id, %{stop_at: utc("20:00")}, actor: ctx.user)
    assert [%{origin: :external, stop_at: stop_at}] = runs("i-1")
    assert stop_at == utc("20:00")
    Scheduling.start_run!(id, %{}, actor: ctx.user)
    assert open_run("i-1").stop_at == utc("20:00")
    assert sent(:start) == []
  end

  test "a start while the instance is stopping waits until AWS reports stopped", %{user: user} do
    cloud_instance("i-1", state: :running)
    Tick.start()
    id = seen("i-1").id
    Scheduling.start_run!(id, %{}, actor: user)
    FakeProvider.lag(:stop, :never)
    Scheduling.stop_run!(id, actor: user)
    assert message(Scheduling.start_run(id, %{}, actor: user)) =~ "hasn't started stopping"

    FakeProvider.change_instance("i-1", state: :stopping)
    Scheduling.start_run!(id, %{}, actor: user)
    assert [%{status: :ended, end_reason: :user_stop}, %{status: :starting}] = runs("i-1")
    FakeClock.advance(minute: 1)
    Tick.run()
    assert sent(:start) == []

    FakeProvider.change_instance("i-1", state: :stopped)
    event_arrives("i-1")
    assert sent(:start) == ["08:01"]
    event_arrives("i-1")
    assert %{status: :running} = open_run("i-1")
  end

  test "stopping before the start is confirmed waits for it, then stops", %{user: user} do
    cloud_instance("i-1")
    Tick.start()
    id = seen("i-1").id
    FakeProvider.lag(:start, 4)
    Scheduling.start_run!(id, %{}, actor: user)
    FakeClock.advance(minute: 1)
    Scheduling.stop_run!(id, actor: user)
    assert %{status: :stopping} = open_run("i-1")

    tick_until("08:20")
    assert length(sent(:start)) == 1 and length(sent(:stop)) == 1
    assert [%{status: :ended, end_reason: :user_stop}] = runs("i-1")
    assert seen("i-1").observed_state == :stopped
  end

  test "an instance never has two open runs" do
    cloud_instance("i-1", state: :running)
    Tick.start()

    assert_raise Exqlite.Error, ~r/UNIQUE/, fn ->
      CloudScheduler.Repo.query!("""
      INSERT INTO runs (instance_id, origin, status, started_at, stop_mode)
      SELECT instance_id, origin, 'stop_failed', started_at, 'indefinite' FROM runs
      """)
    end
  end

  test "waiting for an instance to stop doesn't use up the start's 15 minutes", %{user: user} do
    cloud_instance("i-1", state: :stopping)
    Tick.start()
    Scheduling.start_run!(seen("i-1").id, %{stop_mode: :indefinite}, actor: user)
    tick_until("08:20")
    assert %{status: :starting} = open_run("i-1")

    FakeProvider.change_instance("i-1", state: :stopped)
    FakeProvider.lag(:start, 4)
    tick_until("08:40")
    assert sent(:start) == ["08:21", "08:23"]
    assert [%{status: :running, stop_mode: :indefinite}] = runs("i-1")
  end
end
