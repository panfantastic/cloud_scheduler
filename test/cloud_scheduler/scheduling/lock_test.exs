defmodule CloudScheduler.Scheduling.LockTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Inventory, Scheduling, Tick}

  alias CloudScheduler.Inventory.Poller

  @moduletag :capture_log

  setup do
    put_setting(:account_admin_emails, ["boss@example.com"])
    account(specific_slack_channel: "ops")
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

  defp lock(ctx, who \\ :priya), do: Inventory.lock_instance(ctx.id, actor: ctx[who])
  defp message({:error, error}), do: Exception.message(error)

  defp holder, do: Inventory.get_instance!(seen("i-1").id, load: :locked_by_email).locked_by_email

  defp keep_locked(ctx) do
    ok!(lock(ctx))
    ok!(Inventory.set_unlock_on_stop(ctx.id, false, actor: ctx.priya))
  end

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
    assert message(Inventory.unlock_instance(ctx.id, actor: ctx.sam)) =~ "priya@example.com has"
    assert FakeProvider.calls(:stop) == []
    assert length(Scheduling.list_schedules!(ctx.id)) == 1

    order = [:time, :extend, :set, :follow, :start, :add, :edit, :remove, :stop]
    changes = changes(ctx, ctx.priya)
    for name <- order, do: ok!(changes[name].())
    assert length(FakeProvider.calls(:stop)) == 1
  end

  test "S64 a lock: an admin has to say that they know about it", ctx do
    schedule("i-1", run_minutes: 300)
    lock(ctx)

    for {name, change} <- changes(ctx, ctx.boss) do
      assert {name, true} == {name, message(change.()) =~ "set override_lock to true"}
    end

    changes = changes(ctx, ctx.boss, %{override_lock: true})
    for name <- [:extend, :set, :follow, :add, :edit], do: ok!(changes[name].())
    assert holder() == "priya@example.com"
    assert message(lock(ctx, :boss)) =~ "Unlock it first"
    assert {:ok, run} = changes[:stop].()
    assert run.last_touched_by_email in [nil, "boss@example.com"]
  end

  test "S64 a lock: over when its holder ends it, or when the instance stops", ctx do
    lock(ctx)
    assert {:ok, %{locked_by_email: nil}} = Inventory.unlock_instance(ctx.id, actor: ctx.priya)
    assert {:ok, _run} = Scheduling.extend_run(ctx.id, 60, actor: ctx.sam)

    lock(ctx)
    Scheduling.stop_run!(ctx.id, actor: ctx.priya)
    assert message(lock(ctx)) =~ "only be locked while it is on"
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("10:02")
    assert open_run("i-1") == nil
    assert holder() == nil
    assert {:ok, _run} = Scheduling.start_run(ctx.id, actor: ctx.sam)
  end

  test "S64 a lock: one that is off can't be locked", ctx do
    result = Inventory.lock_instance(seen("i-off").id, actor: ctx.priya)
    assert message(result) =~ "only be locked while it is on"
    assert message(Inventory.lock_instance(ctx.id)) =~ "signed in"
  end

  test "S64 a lock: the stop time still counts, and whoever locked it gets a message", ctx do
    Scheduling.extend_run!(ctx.id, 60, actor: ctx.sam)
    lock(ctx)
    tick_until("14:01")
    assert Enum.sort(alerted()) == [{:channel, "ops"}, {:user, "priya@example.com"}]
    assert sent(:stop) == ["14:00"]
  end

  test "S64 a lock: a new holder gets a message, also when the one before had theirs", ctx do
    # The stop is at 13:00.
    CloudScheduler.Accounts.set_warn_minutes!(ctx.priya, 120)
    CloudScheduler.Accounts.set_warn_minutes!(ctx.sam, 30)
    tick_until("10:30")
    lock(ctx)
    tick_until("11:30")
    assert alerted() == [{:user, "priya@example.com"}]
    ok!(Inventory.unlock_instance(ctx.id, actor: ctx.priya))
    lock(ctx, :sam)
    tick_until("12:40")
    assert alerted() == [{:user, "priya@example.com"}, {:user, "sam@example.com"}]
  end

  test "S64 a lock: it stays with its holder whatever an admin changes", ctx do
    keep_locked(ctx)
    schedule("i-1", [], ctx.priya)
    boss = changes(ctx, ctx.boss, %{override_lock: true})

    for name <- [:extend, :set, :time, :start, :follow, :add, :edit, :remove, :stop] do
      boss[name].()
      assert {name, holder()} == {name, "priya@example.com"}
    end
  end

  defp alerted, do: for(%{target: target} <- FakeNotifier.messages(), do: target)

  test "S64 a lock: a dry-run stop ends it too", ctx do
    lock(ctx)
    put_setting(:power_actions, :dry_run)
    Scheduling.stop_run!(ctx.id, actor: ctx.priya)
    assert open_run("i-1") == nil
    assert holder() == nil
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

  test "S71 unlock when it stops: ticked, a stop outside the app ends the lock at once", ctx do
    assert {:ok, %{unlock_on_stop: true}} = lock(ctx)
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("10:10")
    assert open_run("i-1") == nil
    assert holder() == nil
  end

  test "S71 unlock when it stops: unticked, the lock outlives every stop", ctx do
    keep_locked(ctx)
    assert %{unlock_on_stop: false} = seen("i-1")

    # Outside the app.
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("10:10")
    assert open_run("i-1") == nil
    assert holder() == "priya@example.com"

    assert message(Scheduling.start_run(ctx.id, actor: ctx.sam)) =~ "priya@example.com has locked"
    assert message(Scheduling.start_run(ctx.id, actor: ctx.boss)) =~ "set override_lock to true"
    assert FakeProvider.calls(:start) == []

    # By the app, after the holder has started it.
    ok!(Scheduling.start_run(ctx.id, actor: ctx.priya))
    FakeProvider.change_instance("i-1", state: :running)
    tick_until("10:20")
    ok!(Scheduling.stop_run(ctx.id, actor: ctx.priya))
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("10:30")
    assert open_run("i-1") == nil
    assert holder() == "priya@example.com"

    ok!(Scheduling.start_run(ctx.id, %{override_lock: true}, actor: ctx.boss))
    assert holder() == "priya@example.com"
  end

  test "S71 unlock when it stops: unticked, a schedule still starts it and the holder is warned",
       ctx do
    keep_locked(ctx)

    Scheduling.create_schedule!(
      %{instance_id: ctx.id, cron: "0 12 * * *", timezone: "Etc/UTC", run_minutes: 60},
      actor: ctx.priya
    )

    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("12:01")
    assert open_run("i-1").origin == :cron
    FakeProvider.change_instance("i-1", state: :running)
    tick_until("12:58")
    assert Enum.sort(alerted()) == [{:channel, "ops"}, {:user, "priya@example.com"}]
    assert holder() == "priya@example.com"
  end

  test "S71 unlock when it stops: ticked again while it is off, the next stop ends it", ctx do
    keep_locked(ctx)
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("10:10")
    ok!(Inventory.set_unlock_on_stop(ctx.id, true, actor: ctx.priya))
    tick_until("10:20")
    assert holder() == "priya@example.com"

    FakeProvider.change_instance("i-1", state: :running)
    tick_until("10:30")
    assert holder() == "priya@example.com"
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("10:40")
    assert holder() == nil
  end

  test "S71 unlock when it stops: ticked again while it is stopping, that stop ends it", ctx do
    keep_locked(ctx)
    FakeProvider.change_instance("i-1", state: :stopping)
    Poller.poll_all()
    assert open_run("i-1") == nil
    ok!(Inventory.set_unlock_on_stop(ctx.id, true, actor: ctx.priya))
    assert holder() == "priya@example.com"
    FakeProvider.change_instance("i-1", state: :stopped)
    Poller.poll_all()
    assert holder() == nil
  end

  test "S71 unlock when it stops: ticked, a stop while the account was off ends it", ctx do
    keep_locked(ctx)
    account = Inventory.get_instance!(ctx.id, load: :account).account
    Inventory.set_account_status!(account, :off)
    ok!(Inventory.set_unlock_on_stop(ctx.id, true, actor: ctx.priya))
    FakeProvider.change_instance("i-1", state: :stopped)
    account.id |> Inventory.get_account!() |> Inventory.set_account_status!(:on)
    Poller.poll_all()
    assert holder() == nil
  end

  test "S71 unlock when it stops: ticked, a start that fails ends it too", ctx do
    keep_locked(ctx)
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("10:10")
    ok!(Inventory.set_unlock_on_stop(ctx.id, true, actor: ctx.priya))
    FakeProvider.fail([call: :start], "No capacity")
    Scheduling.start_run(ctx.id, actor: ctx.priya)
    tick_until("11:00")
    assert open_run("i-1") == nil
    assert holder() == nil
  end

  test "S71 unlock when it stops: only the holder or an admin changes the tick", ctx do
    set = &Inventory.set_unlock_on_stop(ctx.id, &1, &2, actor: &3)
    assert message(set.(false, %{}, ctx.sam)) =~ "Nobody has locked this instance"
    ok!(lock(ctx))
    assert message(set.(false, %{override_lock: true}, ctx.sam)) =~ "priya@example.com has locked"
    assert message(set.(false, %{}, ctx.boss)) =~ "override_lock"
    assert {:ok, %{unlock_on_stop: false}} = set.(false, %{override_lock: true}, ctx.boss)
    assert holder() == "priya@example.com"

    # A new lock starts ticked.
    ok!(Inventory.unlock_instance(ctx.id, actor: ctx.priya))
    assert {:ok, %{unlock_on_stop: true}} = lock(ctx, :sam)
  end

  test "S71 unlock when it stops: an admin can end someone else's lock, on or off", ctx do
    keep_locked(ctx)
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("10:10")

    assert message(Inventory.unlock_instance(ctx.id, %{override_lock: true}, actor: ctx.sam)) =~
             "priya@example.com has locked"

    assert message(Inventory.unlock_instance(ctx.id, actor: ctx.boss)) =~ "override_lock"
    assert holder() == "priya@example.com"

    assert {:ok, %{locked_by_email: nil}} =
             Inventory.unlock_instance(ctx.id, %{override_lock: true}, actor: ctx.boss)
  end

  test "S71 unlock when it stops: an instance that is gone or not managed has no lock", ctx do
    for change <- [[state: :terminated], [tags: %{"InstanceScheduler" => "false"}]],
        state <- [:running, :stopped] do
      FakeProvider.change_instance("i-1",
        state: :running,
        tags: %{"InstanceScheduler" => "true"}
      )

      Poller.poll_all()
      keep_locked(ctx)
      FakeProvider.change_instance("i-1", state: state)
      Poller.poll_all()
      assert holder() == "priya@example.com"
      FakeProvider.change_instance("i-1", change)
      Poller.poll_all()
      assert {change, state, holder()} == {change, state, nil}
    end
  end

  defp ok!(:ok), do: :ok
  defp ok!({:ok, result}), do: result
end
