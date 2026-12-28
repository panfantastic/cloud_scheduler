defmodule CloudScheduler.FakesTest do
  use CloudScheduler.DataCase

  @account %{account_ref: "111111111111"}
  @instance %{external_id: "i-1", region: "eu-west-1", account: @account}

  describe "clock" do
    test "moves only when told to" do
      start = FakeClock.now()
      assert CloudScheduler.Clock.now() == start

      FakeClock.advance(minute: 5)
      assert DateTime.diff(CloudScheduler.Clock.now(), start, :minute) == 5

      FakeClock.set(~U[2026-03-29 01:00:00Z])
      assert CloudScheduler.Clock.now() == ~U[2026-03-29 01:00:00.000000Z]
    end
  end

  describe "provider" do
    setup do
      FakeProvider.put_instance("111111111111", "eu-west-1", "i-1",
        tags: %{"InstanceScheduler" => "true"}
      )
    end

    test "records calls and changes state" do
      assert :ok = FakeProvider.start(@instance)
      assert {:ok, %{state: :running}} = FakeProvider.get_instance(@instance)
      assert :ok = FakeProvider.stop(@instance)
      assert {:ok, [%{state: :stopped}]} = FakeProvider.list_instances(@account, "eu-west-1")

      assert [:start, :get_instance, :stop, :list_instances] =
               Enum.map(FakeProvider.calls(), & &1.call)

      assert [%{instance_id: "i-1", account_ref: "111111111111"}] = FakeProvider.calls(:stop)
    end

    test "fails only the calls it is told to" do
      FakeProvider.fail([call: :stop], "RequestLimitExceeded")
      assert {:error, "RequestLimitExceeded"} = FakeProvider.stop(@instance)
      assert :ok = FakeProvider.start(@instance)

      FakeProvider.fail([account_ref: "222222222222"], "AccessDenied")

      assert {:error, "AccessDenied"} =
               FakeProvider.list_instances(%{account_ref: "222222222222"}, "eu-west-1")

      assert {:ok, [_]} = FakeProvider.list_instances(@account, "eu-west-1")

      FakeProvider.recover()
      assert :ok = FakeProvider.stop(@instance)
      assert length(FakeProvider.calls(:stop)) == 2
    end

    test "lags on the fake clock, or for ever" do
      FakeProvider.lag(:start, 3)
      assert :ok = FakeProvider.start(@instance)
      FakeClock.advance(minute: 2)
      assert {:ok, %{state: :stopped}} = FakeProvider.get_instance(@instance)
      FakeClock.advance(minute: 1)
      assert {:ok, %{state: :running}} = FakeProvider.get_instance(@instance)

      FakeProvider.lag(:stop, :never)
      assert :ok = FakeProvider.stop(@instance)
      FakeClock.advance(day: 1)
      assert {:ok, %{state: :running}} = FakeProvider.get_instance(@instance)
    end

    test "repeating a request doesn't restart its lag" do
      FakeProvider.lag(:start, 10)
      assert :ok = FakeProvider.start(@instance)
      FakeClock.advance(minute: 6)
      assert :ok = FakeProvider.start(@instance)
      FakeClock.advance(minute: 4)
      assert {:ok, %{state: :running}} = FakeProvider.get_instance(@instance)
    end

    test "instances change and vanish outside the app, and accounts are separate" do
      FakeProvider.change_instance("i-1", state: :running, tags: %{})
      assert {:ok, %{state: :running, tags: tags}} = FakeProvider.get_instance(@instance)
      assert tags == %{}

      other = %{@instance | account: %{account_ref: "222222222222"}}
      assert {:error, :not_found} = FakeProvider.get_instance(other)

      FakeProvider.remove_instance("i-1")
      assert {:error, :not_found} = FakeProvider.get_instance(@instance)
    end
  end

  describe "event source" do
    test "delivers in the order given, repeats, and redelivers until deleted" do
      first = FakeEventSource.event("111111111111", "eu-west-1", "i-1")
      second = FakeEventSource.event("111111111111", "eu-west-1", "i-2", kind: :tag_change)
      FakeEventSource.send_events("queue", [second, first, second])

      assert {:ok, [a, b, c]} = FakeEventSource.receive_events(queue())
      assert ["i-2", "i-1", "i-2"] = Enum.map([a, b, c], & &1.instance_id)

      :ok = FakeEventSource.delete_event(queue(), a)
      assert {:ok, [^b, ^c]} = FakeEventSource.receive_events(queue())
      assert {:ok, []} = FakeEventSource.receive_events(queue("other"))
    end

    test "withholds events and fails when told to" do
      event = FakeEventSource.event("111111111111", "eu-west-1", "i-1")
      FakeEventSource.withhold()
      FakeEventSource.send_events("queue", [event])
      assert {:ok, []} = FakeEventSource.receive_events(queue())
      FakeEventSource.release()
      assert {:ok, [_]} = FakeEventSource.receive_events(queue())

      FakeEventSource.fail("AccessDenied")
      assert {:error, "AccessDenied"} = FakeEventSource.receive_events(queue())
      FakeEventSource.recover()
      assert {:ok, [_]} = FakeEventSource.receive_events(queue())
    end
  end

  describe "notifier" do
    test "records messages and fails when told to" do
      assert :ok = FakeNotifier.notify({:user, "sam@example.com"}, "Stopping soon")
      FakeNotifier.fail("channel_not_found")
      assert {:error, "channel_not_found"} = FakeNotifier.notify({:channel, "#ops"}, "Hello")

      assert [%{target: {:user, "sam@example.com"}, message: "Stopping soon"}] =
               FakeNotifier.messages()

      assert [_, %{result: {:error, "channel_not_found"}}] = FakeNotifier.attempts()
    end
  end
end
