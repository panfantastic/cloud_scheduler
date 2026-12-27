defmodule CloudScheduler.Inventory.EventsTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Inventory, Tick}
  alias CloudScheduler.Inventory.Events

  @moduletag :capture_log

  setup do
    main = account()
    lab = account(name: "Lab", account_ref: "222222222222")
    cloud_instance("i-1")
    cloud_instance("i-2")
    cloud_instance("i-lab", account_ref: "222222222222")
    Tick.start()
    {:ok, main: main, lab: lab}
  end

  defp event(id, ref \\ "111111111111", opts \\ []) do
    FakeEventSource.event(ref, "eu-west-1", id, opts)
  end

  defp left, do: FakeEventSource.receive_events("queue")

  test "S27 events arrive: only that instance is read, through its own account", %{lab: lab} do
    Inventory.subscribe()
    before = length(FakeProvider.calls())
    FakeProvider.change_instance("i-lab", state: :running)
    FakeProvider.change_instance("i-1", state: :running)
    FakeEventSource.send_events("queue", [event("i-lab", "222222222222")])
    FakeClock.advance(second: 5)

    assert {:ok, 1} = Events.handle_batch("queue")

    assert [%{call: :get_instance, instance_id: "i-lab", account_ref: "222222222222"}] =
             Enum.drop(FakeProvider.calls(), before)

    assert seen("i-lab").observed_state == :running
    assert seen("i-1").observed_state == :stopped
    assert_received :inventory_changed
    assert left() == {:ok, []}

    [status] = Inventory.get_account!(lab.id, load: [:region_statuses]).region_statuses
    assert status.last_event_at == FakeClock.now()
  end

  test "S27 events arrive: a changed tag is noticed too" do
    FakeProvider.change_instance("i-1", tags: %{"InstanceScheduler" => "false"})
    FakeEventSource.send_events("queue", [event("i-1", "111111111111", kind: :tag_change)])
    {:ok, 1} = Events.handle_batch("queue")
    refute seen("i-1").managed
  end

  test "S28 repeated and late events: the app shows what AWS reports" do
    started = event("i-1")
    FakeProvider.change_instance("i-1", state: :running)
    FakeClock.advance(minute: 1)
    stopped = event("i-1")
    FakeProvider.change_instance("i-1", state: :stopped)

    FakeEventSource.send_events("queue", [stopped, started, stopped, started])
    assert {:ok, 4} = Events.handle_batch("queue")

    assert seen("i-1").observed_state == :stopped
    assert left() == {:ok, []}
  end

  test "an event that can't be handled stays on the queue", %{main: main} do
    FakeProvider.change_instance("i-1", state: :running)
    FakeProvider.fail([call: :get_instance], "Unavailable")
    FakeEventSource.send_events("queue", [event("i-1")])
    {:ok, 1} = Events.handle_batch("queue")

    assert {:ok, [_]} = left()
    assert seen("i-1").observed_state == :stopped
    [status] = Inventory.get_account!(main.id, load: [:region_statuses]).region_statuses
    assert %{last_error: "Unavailable", last_event_at: nil} = status

    FakeProvider.recover()
    {:ok, 1} = Events.handle_batch("queue")
    assert seen("i-1").observed_state == :running
    assert left() == {:ok, []}
  end

  test "a library that breaks doesn't stop the listener" do
    FakeEventSource.send_events("queue", [event("i-1")])
    FakeProvider.fail([call: :get_instance], :exit)
    assert {:ok, 1} = Events.handle_batch("queue")
    assert {:ok, [_]} = left()

    FakeEventSource.fail(:exit)
    assert {:error, error} = Events.handle_batch("queue")
    assert error =~ "the_library_exited"
  end

  test "an instance that no longer exists is gone, and unknown accounts are ignored" do
    before = length(FakeProvider.calls())
    FakeEventSource.send_events("queue", [event("i-9", "999999999999")])
    {:ok, 1} = Events.handle_batch("queue")
    assert length(FakeProvider.calls()) == before

    FakeProvider.remove_instance("i-1")
    FakeEventSource.send_events("queue", [event("i-1")])
    {:ok, 1} = Events.handle_batch("queue")
    assert seen("i-1").observed_state == :gone
    assert listed() == ["i-2", "i-lab"]
    assert left() == {:ok, []}
  end
end
