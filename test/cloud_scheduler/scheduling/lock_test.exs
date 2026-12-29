defmodule CloudScheduler.Scheduling.LockTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Scheduling, Tick}

  @moduletag :capture_log

  setup do
    put_setting(:account_admin_emails, ["boss@example.com"])
    account(default_slack_channel: "ops")
    at("10:00")
    cloud_instance("i-1", state: :running)
    cloud_instance("i-off")
    Tick.start()

    {:ok,
     id: seen("i-1").id,
     sam: user(),
     priya: user("priya@example.com"),
     boss: user("boss@example.com")}
  end

  defp lock(ctx, who \\ :priya), do: Scheduling.lock_instance(ctx.id, actor: ctx[who])
  defp message({:error, error}), do: Exception.message(error)

  defp holder,
    do: Scheduling.get_open_run!(seen("i-1").id, load: :locked_by_email).locked_by_email

  # Everything that changes an instance, as one user.
  defp changes(ctx, user, more \\ %{}) do
    schedule = Scheduling.list_schedules!(ctx.id) |> hd()
    one = %{instance_id: ctx.id, cron: "0 8 * * *", timezone: "Etc/UTC"}

    %{
      start: fn -> Scheduling.start_run(ctx.id, Map.put(more, :minutes, 60), actor: user) end,
      set: fn ->
        Scheduling.set_stop_time(ctx.id, Map.put(more, :stop_mode, :indefinite), actor: user)
      end,
      time: fn ->
        Scheduling.set_stop_time(ctx.id, Map.put(more, :stop_at, utc("20:00")), actor: user)
      end,
      extend: fn -> Scheduling.extend_run(ctx.id, 60, more, actor: user) end,
      follow: fn -> Scheduling.follow_schedule(ctx.id, more, actor: user) end,
      add: fn -> Scheduling.create_schedule(Map.merge(one, more), actor: user) end,
      edit: fn ->
        Scheduling.update_schedule(schedule, Map.put(more, :run_minutes, 200), actor: user)
      end,
      remove: fn -> remove(schedule, more, user) end,
      stop: fn -> Scheduling.stop_run(ctx.id, more, actor: user) end
    }
  end

  defp remove(schedule, more, user) do
    with {:ok, schedule} <- Scheduling.get_schedule(schedule.id),
         do: Scheduling.delete_schedule(schedule, more, actor: user)
  end

  test "S64 a lock: only the one who set it can change anything", ctx do
    schedule("i-1", run_minutes: 300)
    assert {:ok, %{locked_by_email: "priya@example.com"}} = lock(ctx)

    for user <- [ctx.sam, nil], {name, change} <- changes(ctx, user, %{override_lock: true}) do
      result = change.()

      assert {name, true} ==
               {name, message(result) =~ "priya@example.com has locked this instance"}
    end

    assert message(lock(ctx, :sam)) =~ "priya@example.com has locked"
    assert message(Scheduling.unlock_instance(ctx.id, actor: ctx.sam)) =~ "priya@example.com has"
    assert FakeProvider.calls(:stop) == []
    assert length(Scheduling.list_schedules!(ctx.id)) == 1

    order = [:time, :extend, :set, :follow, :start, :add, :edit, :remove, :stop]
    changes = changes(ctx, ctx.priya)
    for name <- order, do: ok!(changes[name].())
    assert length(FakeProvider.calls(:stop)) == 1
  end

  test "S64 a lock: an admin has to say that they know about it, and can't take it over", ctx do
    schedule("i-1", run_minutes: 300)
    lock(ctx)

    for {name, change} <- changes(ctx, ctx.boss) do
      assert {name, true} == {name, message(change.()) =~ "set override_lock to true"}
    end

    changes = changes(ctx, ctx.boss, %{override_lock: true})
    for name <- [:extend, :set, :follow, :add, :edit], do: ok!(changes[name].())
    assert holder() == "priya@example.com"
    assert message(lock(ctx, :boss)) =~ "Only they can unlock it"
    assert message(Scheduling.unlock_instance(ctx.id, actor: ctx.boss)) =~ "Only they can unlock"
    assert {:ok, run} = changes[:stop].()
    assert run.last_touched_by_email in [nil, "boss@example.com"]
  end

  test "S64 a lock: over when its holder ends it, or when the instance stops", ctx do
    lock(ctx)
    assert {:ok, %{locked_by_email: nil}} = Scheduling.unlock_instance(ctx.id, actor: ctx.priya)
    assert {:ok, _run} = Scheduling.extend_run(ctx.id, 60, actor: ctx.sam)

    lock(ctx)
    Scheduling.stop_run!(ctx.id, actor: ctx.priya)
    assert message(lock(ctx)) =~ "only be locked while it is on"
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("10:02")
    assert open_run("i-1") == nil
    assert {:ok, %{locked_by_email: nil}} = Scheduling.start_run(ctx.id, actor: ctx.sam)
  end

  test "S64 a lock: one that is off can't be locked", ctx do
    result = Scheduling.lock_instance(seen("i-off").id, actor: ctx.priya)
    assert message(result) =~ "only be locked while it is on"
    assert message(Scheduling.lock_instance(ctx.id)) =~ "signed in"
  end

  test "S64 a lock: the stop time still counts, and whoever locked it is warned first", ctx do
    Scheduling.extend_run!(ctx.id, 60, actor: ctx.sam)
    lock(ctx)
    FakeNotifier.fail("no", &(&1 == {:user, "priya@example.com"}))
    tick_until("14:01")

    assert for(%{target: target} <- FakeNotifier.attempts(), do: target) ==
             [{:user, "priya@example.com"}, {:user, "sam@example.com"}]

    assert sent(:stop) == ["14:00"]
  end

  test "S64 a lock: set after someone else was warned, it gets a warning of its own", ctx do
    # The stop is at 13:00.
    tick_until("12:50")
    lock(ctx)
    tick_until("12:59")

    assert for(%{target: target} <- FakeNotifier.messages(), do: target) ==
             [{:channel, "ops"}, {:user, "priya@example.com"}]
  end

  test "S64 a lock: a warning reaches the holder of a stop that someone else set late", ctx do
    Scheduling.set_stop_time!(ctx.id, %{stop_at: utc("10:10")}, actor: ctx.sam)
    tick_until("10:01")
    assert FakeNotifier.messages() == []
    lock(ctx)
    tick_until("10:03")
    assert [%{target: {:user, "priya@example.com"}}] = FakeNotifier.messages()
  end

  test "S64 a lock: a dry-run stop ends it too", ctx do
    lock(ctx)
    put_setting(:power_actions, :dry_run)
    Scheduling.stop_run!(ctx.id, actor: ctx.priya)
    assert open_run("i-1") == nil
  end

  test "S64 a lock: a schedule still moves the stop", ctx do
    lock(ctx)

    Scheduling.create_schedule!(
      %{instance_id: ctx.id, cron: "0 12 * * *", timezone: "Etc/UTC", run_minutes: 300},
      actor: ctx.priya
    )

    tick_until("12:01")
    assert open_run("i-1").stop_at == utc("17:00")
    assert holder() == "priya@example.com"
  end

  defp ok!(:ok), do: :ok
  defp ok!({:ok, result}), do: result
end
