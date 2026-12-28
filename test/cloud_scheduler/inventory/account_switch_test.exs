defmodule CloudScheduler.Inventory.AccountSwitchTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Inventory, Scheduling, Tick}

  alias CloudScheduler.Inventory.{
    AccountSwitch,
    Checks,
    EventListener,
    EventQueues,
    Events,
    Poller
  }

  @moduletag :capture_log

  setup do
    main = account(event_queue_name: "scheduler")
    account(name: "Lab", account_ref: "222222222222")
    cloud_instance("i-1", state: :running)
    cloud_instance("i-2")
    cloud_instance("i-lab", state: :running, account_ref: "222222222222")
    at("15:00")
    Tick.start()
    {:ok, main: main}
  end

  defp now(account), do: Inventory.get_account!(account.id)

  defp switch_on(account) do
    AccountSwitch.on(now(account))
    wait_until_checked()
  end

  defp wait_until_checked do
    unless Checks.running() == [] do
      Process.sleep(5)
      wait_until_checked()
    end
  end

  defp main_calls, do: Enum.filter(FakeProvider.calls(), &(&1.account_ref == "111111111111"))

  test "S57 switched off: nothing more is done there, and other accounts carry on", %{main: main} do
    schedule("i-2", cron: "0 16 * * *")
    [queue] = EventQueues.all()
    before = length(main_calls())
    assert Enum.map(AccountSwitch.due_to_stop(main), & &1.external_id) == ["i-1"]

    AccountSwitch.off(main)
    assert now(main).status == :off
    assert [%{status: :ended, end_reason: :account_off, stop_at: stop_at}] = runs("i-1")
    assert stop_at == utc("18:00")

    assert Enum.count(FakeNotifier.attempts(), &(inspect(&1) =~ "i-1")) == 0
    tick_until("18:01")
    assert Enum.count(FakeNotifier.attempts(), &(inspect(&1) =~ "i-1")) == 0
    assert length(main_calls()) == before
    assert sent(:stop) == ["18:00"]
    assert runs("i-2") == []
    assert listed() == ["i-lab"]
    assert EventQueues.all() == []
    assert EventListener.turn(queue) == :over

    assert {:error, error} = Scheduling.start_run(seen("i-1").id, %{}, actor: user())
    assert Exception.message(error) =~ "account is switched off"
    assert length(main_calls()) == before
  end

  test "S57 switched off: what was on its way is dropped", %{main: main} do
    # A start that AWS hasn't accepted yet.
    FakeProvider.fail([call: :start], "Unavailable")
    Scheduling.start_run!(seen("i-2").id, %{}, actor: user())
    AccountSwitch.off(main)
    FakeProvider.recover()
    before = length(FakeProvider.calls(:start))
    tick_until("15:20")
    assert length(FakeProvider.calls(:start)) == before
    assert [%{end_reason: :account_off, power_actions: [%{status: :failed}]}] = runs("i-2")

    # A reading that began before it was switched off comes in after.
    region = &%{&1 | status: :on}
    switch_on(main)
    Poller.poll_account(now(main))
    account = region.(now(main))
    AccountSwitch.off(account)
    Poller.poll_account(account)
    assert open_run("i-1") == nil

    FakeEventSource.send_events("queue", [
      FakeEventSource.event("111111111111", "eu-west-1", "i-1")
    ])

    before = length(main_calls())
    assert {:ok, 1} = Events.handle_batch(queue())
    assert length(main_calls()) == before
  end

  test "S57 switched on again: running instances get a stop time, and schedules count", ctx do
    schedule("i-2", cron: "0 16 * * *")
    schedule("i-2", cron: "0 10 * * *", run_minutes: 60)
    AccountSwitch.off(ctx.main)
    at("16:30")
    switch_on(ctx.main)
    Tick.run()

    assert %{origin: :external, stop_at: stop} = open_run("i-1")
    assert stop == utc("19:30")
    # Like after downtime: the one that is still under way, with its own stop.
    assert %{origin: :cron, stop_at: stop} = open_run("i-2")
    assert stop == utc("19:00")
  end

  test "S57 switched on again: events from meanwhile don't count from when they happened", ctx do
    AccountSwitch.off(ctx.main)
    FakeProvider.change_instance("i-2", state: :running)
    at("20:30")
    switch_on_unread(ctx.main)
    event_arrives("i-2", at: utc("15:30"))
    assert %{origin: :external, stop_at: stop} = open_run("i-2")
    assert stop == utc("23:30")
  end

  # Its events can come in before it has been polled.
  defp switch_on_unread(account),
    do: Inventory.set_account_status!(now(account), :on)

  test "S57 switched off: also with a check of it waiting for another", %{main: main} do
    FakeProvider.hold(:list_instances, "111111111111")
    Checks.start([main])
    Checks.start([main], :again)
    AccountSwitch.off(main)
    FakeProvider.release()
    wait_until_checked()
    assert Enum.count(main_calls(), &(&1.call == :renew_credentials)) == 1
  end

  test "S58 removed: switching it off on an old page doesn't bring it back", %{main: main} do
    AccountSwitch.remove(main)
    assert %{status: :removed} = AccountSwitch.off(main)
    assert now(main).status == :removed
  end

  test "S58 removed: gone from everywhere, and back with its history when added again", ctx do
    schedule("i-2")
    AccountSwitch.remove(ctx.main)
    assert Enum.map(Inventory.list_kept_accounts!(), & &1.name) == ["Lab"]
    assert listed() == ["i-lab"]
    assert [%{end_reason: :account_off}] = runs("i-1")
    before = length(main_calls())
    tick_until("15:10")
    assert length(main_calls()) == before

    account = Inventory.restore_account!(now(ctx.main), %{name: "Back", regions: ["eu-west-1"]})
    assert %{status: :on, name: "Back", id: id} = account
    assert id == ctx.main.id
    Tick.run()
    assert [%{end_reason: :account_off}, %{status: :running}] = runs("i-1")
    assert [_] = Scheduling.list_schedules!(seen("i-2").id)
  end
end
