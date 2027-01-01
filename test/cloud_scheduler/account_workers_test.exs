defmodule CloudScheduler.AccountWorkersTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{AccountWorkers, Inventory, Scheduling, Tick}
  alias CloudScheduler.Inventory.AccountSwitch

  @moduletag :capture_log

  @slow "222222222222"

  setup do
    account()
    slow = account(name: "Slow", account_ref: @slow)
    cloud_instance("i-1", state: :running)
    cloud_instance("i-2")
    cloud_instance("i-slow", account_ref: @slow, state: :running)
    cloud_instance("i-slow-2", account_ref: @slow)
    at("15:00")
    Tick.start()
    for id <- ["i-2", "i-slow-2"], do: schedule(id, cron: "0 18 * * *", run_minutes: 5)
    {:ok, slow: slow}
  end

  defp running(opts \\ []),
    do: start_supervised!({AccountWorkers, [settle: 1, again: 20] ++ opts})

  defp comes_true(check, tries \\ 400) do
    cond do
      check.() -> :ok
      tries == 0 -> flunk("It didn't happen.")
      true -> Process.sleep(5) && comes_true(check, tries - 1)
    end
  end

  defp calls_in(ref), do: Enum.count(FakeProvider.calls(), &(&1.account_ref == ref))
  defp state(id), do: seen(id).observed_state

  test "S61 a slow account: the others stop, start and are polled on time" do
    # It answers nothing at all, not even at the start.
    for call <- [:list_instances, :get_instance, :start, :stop],
        do: FakeProvider.hold(call, @slow)

    running()
    at("18:00")
    Inventory.broadcast_change()
    comes_true(fn -> state("i-1") == :stopped and state("i-2") == :running end)

    # Again, with the slow one still under way since before.
    at("18:05")
    cloud_instance("i-3")
    Inventory.broadcast_change()
    comes_true(fn -> state("i-2") == :stopped end)
    assert state("i-slow") == :running
    assert state("i-slow-2") == :stopped

    FakeProvider.release()
    comes_true(fn -> state("i-slow") == :stopped end)
  end

  test "S61 a slow account: polling the others goes on, and it catches up" do
    FakeProvider.hold(:list_instances, @slow)
    running(interval: 20)
    # Each time that it is due, and not only at the start.
    for {time, id} <- [{"15:10", "i-3"}, {"15:20", "i-4"}] do
      at(time)
      cloud_instance(id)
      comes_true(fn -> seen(id) != nil end)
    end

    cloud_instance("i-slow-3", account_ref: @slow)
    assert seen("i-slow-3") == nil
    FakeProvider.release()
    at("15:30")
    comes_true(fn -> seen("i-slow-3") != nil end)
  end

  test "S93 alerts on time: also while AWS doesn't answer a poll", %{slow: slow} do
    put_setting(:slack_bot_token, "xoxb-test")
    Inventory.update_account!(slow, %{specific_slack_channel: "ops"})
    FakeProvider.hold(:list_instances, @slow)
    running()
    at("17:50")
    Inventory.broadcast_change()
    comes_true(fn -> FakeNotifier.messages() != [] end)
    assert [%{target: {:channel, "ops"}}] = FakeNotifier.messages()
    FakeProvider.release()
  end

  test "S93 alerts on time: a stop that is set for soon is told without waiting a minute" do
    sam = user()
    running()
    id = seen("i-1").id
    Inventory.lock_instance!(id, actor: sam)
    at("15:10")
    soon = DateTime.add(FakeClock.now(), 40)
    Scheduling.set_stop_time!(id, %{stop_at: soon}, actor: sam)
    comes_true(fn -> FakeNotifier.messages() != [] end)
    assert [%{target: {:user, "sam@example.com"}, message: message}] = FakeNotifier.messages()
    assert message.title =~ "stops at 15:10"
    assert sent(:stop) == []
  end

  test "S93 alerts on time: one that Slack doesn't answer holds up no other" do
    sam = user()
    put_setting(:default_slack_channel, "ops")
    running()
    FakeNotifier.hang()
    Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: utc("15:10")}, actor: sam)
    comes_true(fn -> FakeNotifier.attempts() != [] end)
    FakeNotifier.recover()
    cloud_instance("i-3", state: :running)
    Inventory.Poller.poll_all()
    Scheduling.set_stop_time!(seen("i-3").id, %{stop_at: utc("15:05")}, actor: sam)
    comes_true(fn -> FakeNotifier.messages() != [] end)
    assert [%{message: %{title: title}}] = FakeNotifier.messages()
    assert title =~ "15:05"
    stop_alerts()
  end

  # Those that hang would outlive the test.
  defp stop_alerts do
    for pid <- Task.Supervisor.children(CloudScheduler.TaskSupervisor),
        do: Process.exit(pid, :kill)
  end

  test "S93 alerts on time: not about one that was stopped while the app was off" do
    put_setting(:first_poll_limit_ms, 5_000)
    put_setting(:default_slack_channel, "ops")
    Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: utc("16:00")}, actor: user())
    at("15:50")
    FakeProvider.change_instance("i-1", state: :stopped)
    FakeProvider.hold(:list_instances, "111111111111")
    running()
    Process.sleep(100)
    assert FakeNotifier.attempts() == []
    FakeProvider.release()
    comes_true(fn -> state("i-1") == :stopped end)
    Process.sleep(50)
    assert FakeNotifier.attempts() == []
  end

  test "S61 a slow account: ending one that hangs doesn't hold up starting another", ctx do
    for call <- [:list_instances, :get_instance], do: FakeProvider.hold(call, @slow)
    running()
    comes_true(fn -> map_size(AccountWorkers.running()) == 2 end)
    AccountSwitch.off(ctx.slow)
    new = account(name: "New", account_ref: "333333333333")
    comes_true(fn -> is_map_key(AccountWorkers.running(), new.id) end)
    assert is_map_key(AccountWorkers.running(), ctx.slow.id)
    FakeProvider.release()
    comes_true(fn -> not is_map_key(AccountWorkers.running(), ctx.slow.id) end)
  end

  test "S61 a slow account: each listens to its own queue" do
    account(name: "Queue", account_ref: "333333333333", event_queue_name: "scheduler")
    cloud_instance("i-q", account_ref: "333333333333")
    running()
    comes_true(fn -> seen("i-q") != nil end)
    FakeProvider.change_instance("i-q", state: :running)

    FakeEventSource.send_events("arn:aws:sqs:eu-west-1:333333333333:scheduler", [
      FakeEventSource.event("333333333333", "eu-west-1", "i-q")
    ])

    comes_true(fn -> state("i-q") == :running end)
  end

  test "one that is added, switched off or on again counts without a restart", %{slow: slow} do
    running()
    account(name: "New", account_ref: "333333333333")
    cloud_instance("i-new", account_ref: "333333333333")
    # Added to the cloud after the account may have been polled.
    comes_true(fn -> calls_in("333333333333") > 0 end)

    AccountSwitch.off(slow)
    comes_true(fn -> map_size(AccountWorkers.running()) == 2 end)
    before = calls_in(@slow)
    at("18:00")
    Inventory.broadcast_change()
    comes_true(fn -> state("i-2") == :running end)
    assert calls_in(@slow) == before

    Inventory.set_account_status!(Inventory.get_account!(slow.id), :on)
    comes_true(fn -> state("i-slow-2") == :running end)
  end

  test "S61 a slow account: a crash in one restarts only that one", %{slow: slow} do
    running()
    comes_true(fn -> map_size(AccountWorkers.running()) == 2 end)
    before = AccountWorkers.running()
    old = before[slow.id]
    Process.exit(old, :kill)
    comes_true(fn -> AccountWorkers.running()[slow.id] not in [nil, old] end)
    assert Map.delete(AccountWorkers.running(), slow.id) == Map.delete(before, slow.id)

    at("18:00")
    Inventory.broadcast_change()
    comes_true(fn -> state("i-slow") == :stopped and state("i-2") == :running end)
  end

  test "each part only looks at its own account", %{slow: slow} do
    at("18:00")
    before = calls_in("111111111111")
    Tick.watch(slow.id)
    Tick.look(slow.id)
    assert calls_in("111111111111") == before
    assert state("i-slow") == :stopped
    assert state("i-slow-2") == :running
    assert state("i-1") == :running
    assert Tick.next_look(utc("18:00"), utc("18:00"), slow.id) == utc("18:05")
    assert Tick.next_look(utc("17:59"), utc("17:59"), slow.id) == utc("18:00")
  end
end
