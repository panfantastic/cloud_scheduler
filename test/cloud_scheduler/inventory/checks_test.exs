defmodule CloudScheduler.Inventory.ChecksTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.Inventory.Checks
  alias CloudScheduler.{FakeProvider, Inventory, Tick}

  @moduletag :capture_log

  defp wait_until_done, do: wait_until_running([])

  defp wait_until_running(ids) do
    unless Checks.running() == ids do
      Process.sleep(5)
      wait_until_running(ids)
    end
  end

  defp polls,
    do: for(call <- FakeProvider.calls(:list_instances), do: {call.account_ref, call.region})

  defp renewed, do: for(call <- FakeProvider.calls(:renew_credentials), do: call.account_ref)

  setup do
    # It lives as long as the app, so an earlier test can have left something in it.
    :ok = Supervisor.terminate_child(CloudScheduler.Supervisor, Checks)
    {:ok, _pid} = Supervisor.restart_child(CloudScheduler.Supervisor, Checks)

    main = account(regions: ["eu-west-1", "eu-west-2"])
    other = account(name: "Other", account_ref: "222222222222")
    Tick.start()
    before = length(polls())
    {:ok, main: main, other: other, before: before}
  end

  test "S56 polled once saved: also when the old values are being checked just then", ctx do
    FakeProvider.hold(:list_instances)
    Checks.start([ctx.other])
    regions = ["eu-west-1", "eu-west-3"]
    account = Inventory.update_account!(ctx.other, %{regions: regions})
    Checks.start([account], :again)
    Checks.start([account], :again)
    FakeProvider.release()
    wait_until_done()

    assert Enum.frequencies(Enum.drop(polls(), ctx.before)) ==
             %{{"222222222222", "eu-west-1"} => 2, {"222222222222", "eu-west-3"} => 1}
  end

  test "S48 check now: one account, once, however often it is asked", ctx do
    Inventory.subscribe()
    FakeProvider.hold(:list_instances)
    Checks.start([ctx.main])
    Checks.start([ctx.main])
    assert_receive :inventory_changed
    assert Checks.running() == [ctx.main.id]
    FakeProvider.release()
    wait_until_done()

    assert Enum.sort(Enum.drop(polls(), ctx.before)) ==
             [{"111111111111", "eu-west-1"}, {"111111111111", "eu-west-2"}]

    assert renewed() == ["111111111111"]

    Checks.start([ctx.main])
    wait_until_done()
    assert length(renewed()) == 2
  end

  test "S48 check now: one that breaks doesn't hold up the other", ctx do
    cloud_instance("i-2", account_ref: "222222222222")
    FakeProvider.fail([account_ref: "111111111111"], :exit)
    Checks.start([ctx.main, ctx.other])
    wait_until_done()

    assert seen("i-2")
    [main, other] = Inventory.list_accounts!()
    assert Enum.all?(main.region_statuses, &(&1.last_error =~ "the_library_exited"))
    assert Enum.all?(other.region_statuses, &(&1.last_error == nil))
  end

  test "S48 check now: a slow one doesn't hold up the other", ctx do
    cloud_instance("i-2", account_ref: "222222222222")
    Inventory.subscribe()
    FakeProvider.hold(:list_instances, "111111111111")
    Checks.start([ctx.main, ctx.other])
    wait_until_running([ctx.main.id])
    assert seen("i-2")
    FakeProvider.release()
    wait_until_done()
  end

  test "S48 check now: one that never finishes is known", ctx do
    FakeProvider.hold(:list_instances)
    Checks.start([ctx.main])

    for pid <- Task.Supervisor.children(CloudScheduler.TaskSupervisor),
        do: Process.exit(pid, :kill)

    wait_until_done()
    assert Checks.broken() == [ctx.main.id]
    FakeProvider.release()
    Checks.start([ctx.main])
    wait_until_done()
    assert Checks.broken() == []
  end

  test "a slow poll that fails doesn't hide that a later check worked", ctx do
    later = DateTime.add(FakeClock.now(), 5)
    Inventory.record_poll!(ctx.other.id, "eu-west-1", later, nil)
    FakeProvider.fail([], "Unavailable")
    CloudScheduler.Inventory.Poller.poll_account(ctx.other)
    [_main, other] = Inventory.list_accounts!()
    assert [%{last_error: nil, last_polled_at: ^later}] = other.region_statuses
  end
end
