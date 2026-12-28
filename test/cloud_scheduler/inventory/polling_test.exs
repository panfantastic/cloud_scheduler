defmodule CloudScheduler.Inventory.PollingTest do
  use CloudScheduler.DataCase

  import ExUnit.CaptureLog

  alias CloudScheduler.{Inventory, Tick}
  alias CloudScheduler.Inventory.{Events, Observer}

  @moduletag :capture_log

  defp status(account, region \\ "eu-west-1") do
    Inventory.get_account!(account.id, load: [:region_statuses]).region_statuses
    |> Enum.find(&(&1.region == region))
  end

  defp polls, do: for(call <- FakeProvider.calls(:list_instances), do: call.region)

  test "S12 failed poll: nothing is marked gone, and the error is kept until it works" do
    account = account(regions: ["eu-west-1", "eu-west-2"])
    cloud_instance("i-1", state: :running)
    cloud_instance("i-2", region: "eu-west-2")
    Tick.start()

    FakeProvider.fail([region: "eu-west-1"], "RequestLimitExceeded: slow down")
    FakeProvider.remove_instance("i-2")
    FakeClock.advance(minute: 7)
    Tick.run()

    assert seen("i-1").observed_state == :running
    assert status(account).last_error == "RequestLimitExceeded: slow down"
    assert seen("i-2").observed_state == :gone
    assert status(account, "eu-west-2").last_error == nil

    FakeProvider.recover()
    FakeClock.advance(minute: 7)
    Tick.run()
    assert status(account).last_error == nil
  end

  test "S12 failed poll: an event neither hides the error nor puts off the next poll" do
    account = account()
    cloud_instance("i-1")
    cloud_instance("i-2")
    FakeProvider.fail([call: :list_instances], "RequestLimitExceeded")
    Tick.start()
    FakeProvider.recover()

    for _ <- 1..7 do
      FakeClock.advance(minute: 1)
      event = FakeEventSource.event(account.account_ref, "eu-west-1", "i-1")
      FakeEventSource.send_events("queue", [event])
      {:ok, 1} = Events.handle_batch(queue())
      assert status(account).last_error == "RequestLimitExceeded"
    end

    assert seen("i-2") == nil
    Tick.run()
    assert seen("i-2").observed_state == :stopped
    assert status(account).last_error == nil
  end

  test "S30 one account fails: even when the library breaks instead of answering" do
    broken = account(name: "Broken")
    account(name: "Working", account_ref: "222222222222")
    cloud_instance("i-2", account_ref: "222222222222")

    for failure <- [:exit, :raise] do
      FakeProvider.recover()
      FakeProvider.fail([account_ref: "111111111111"], failure)
      FakeClock.advance(minute: 7)
      Tick.run()

      assert status(broken).last_error =~ "the_library_exited" or
               status(broken).last_error =~ "the library broke"

      assert seen("i-2").last_seen_at == FakeClock.now()
    end
  end

  test "S29 silence: a quiet region is polled once after 7 minutes, one with an event isn't" do
    account = account(regions: ["eu-west-1", "eu-west-2"])
    cloud_instance("i-quiet")
    cloud_instance("i-loud", region: "eu-west-2")
    Tick.start()
    assert Enum.sort(polls()) == ["eu-west-1", "eu-west-2"]

    FakeProvider.change_instance("i-quiet", state: :running)

    for minute <- 1..6 do
      FakeClock.advance(minute: 1)

      if minute == 4 do
        event = FakeEventSource.event(account.account_ref, "eu-west-2", "i-loud")
        FakeEventSource.send_events("queue", [event])
        {:ok, 1} = Events.handle_batch(queue())
      end

      Tick.run()
    end

    assert length(polls()) == 2
    assert seen("i-quiet").observed_state == :stopped

    FakeClock.advance(minute: 1)
    Tick.run()
    Tick.run()
    assert Enum.drop(polls(), 2) == ["eu-west-1"]
    assert seen("i-quiet").observed_state == :running
  end

  test "a region with constant events is still polled every hour, and so is every one at start" do
    account = account()
    cloud_instance("i-1")
    Tick.start()

    for _ <- 1..60 do
      FakeClock.advance(minute: 1)
      event = FakeEventSource.event(account.account_ref, "eu-west-1", "i-1")
      FakeEventSource.send_events("queue", [event])
      {:ok, 1} = Events.handle_batch(queue())
      Tick.run()
    end

    assert length(polls()) == 2

    # As when the app restarts
    Tick.start()
    assert length(polls()) == 3
  end

  test "ticks that run a little early don't push a poll back a minute" do
    account()
    Tick.start()
    FakeClock.advance(second: 7 * 60 - 1)
    Tick.run()
    assert length(polls()) == 2
  end

  test "S30 one account fails: its error is recorded and the other works normally" do
    broken = account(name: "Broken")
    working = account(name: "Working", account_ref: "222222222222")
    cloud_instance("i-1", state: :running)
    cloud_instance("i-2", state: :running, account_ref: "222222222222")
    FakeProvider.fail([account_ref: "111111111111"], "Can't assume the role: AccessDenied")

    log = capture_log(fn -> Tick.start() end)

    assert log =~ "Can't read Broken eu-west-1: Can't assume the role"
    assert status(broken).last_error == "Can't assume the role: AccessDenied"
    assert status(working).last_error == nil
    assert seen("i-1") == nil
    assert seen("i-2").observed_state == :running
  end

  test "a slow poll doesn't undo what an event has shown since" do
    account = account()
    cloud_instance("i-1", state: :running)
    began = FakeClock.now()
    {:ok, old} = FakeProvider.list_instances(account, "eu-west-1")

    FakeClock.advance(second: 5)
    FakeProvider.change_instance("i-1", state: :stopped)
    cloud_instance("i-new")
    event = &FakeEventSource.event(account.account_ref, "eu-west-1", &1)
    FakeEventSource.send_events("queue", [event.("i-1"), event.("i-new")])
    {:ok, 2} = Events.handle_batch(queue())

    Observer.region_read(account, "eu-west-1", old, began)
    assert seen("i-1").observed_state == :stopped
    assert seen("i-new").observed_state == :stopped
  end
end
