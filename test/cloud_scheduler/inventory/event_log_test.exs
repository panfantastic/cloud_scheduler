defmodule CloudScheduler.Inventory.EventLogTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Inventory, Tick}
  alias CloudScheduler.EventSource.Event
  alias CloudScheduler.Inventory.{AccountSwitch, EventListener, EventLog, EventQueues, Events}

  @moduletag :capture_log

  setup do
    main = account(event_queue_name: "scheduler")
    lab = account(name: "Lab", account_ref: "222222222222")
    cloud_instance("i-1")
    at("15:00")
    Tick.start()
    {:ok, main: main, lab: lab}
  end

  defp event(id, opts \\ []),
    do:
      FakeEventSource.event(opts[:ref] || "111111111111", opts[:region] || "eu-west-1", id, opts)

  # Into the queue of the main account, and read from there.
  defp arrive(events) do
    [queue] = EventQueues.all()
    FakeEventSource.send_events(queue.arn, events)
    EventListener.turn(queue)
  end

  defp log(account), do: Inventory.list_events!(account.id)

  test "S62 the event log: what came, when, and what the app did", %{main: main, lab: lab} do
    FakeProvider.change_instance("i-1", state: :running)

    arrive([
      event("i-1", detail: "running", at: utc("14:58")),
      event("i-1", kind: :tag_change, detail: "Name"),
      event("i-gone")
    ])

    assert [gone, tags, started] = log(main)

    assert %{
             kind: :state_change,
             detail: "running",
             instance_id: "i-1",
             region: "eu-west-1",
             outcome: :read,
             note: "AWS said that it was running.",
             deliveries: 1
           } = started

    assert {started.happened_at, started.received_at} == {utc("14:58"), utc("15:00")}
    assert %{kind: :tag_change, detail: "Name", outcome: :read} = tags
    assert gone.note =~ "doesn't exist any more"
    assert log(lab) == []
  end

  test "S62 the event log: why one was ignored", %{main: main, lab: lab} do
    arrive([
      event("i-1", ref: "222222222222"),
      event("i-1", region: "eu-west-9"),
      %Event{receipt: "", message_id: "", kind: :other, detail: "Scheduled Event"}
    ])

    assert [other, region, account] = log(main)
    assert Enum.all?([other, region, account], &(&1.outcome == :ignored))
    assert account.note =~ "another account, 222222222222"
    assert region.note =~ "eu-west-9 isn't one of the account's regions"
    assert %{kind: :other, detail: "Scheduled Event", happened_at: nil, instance_id: nil} = other
    assert log(lab) == []
    # None of them comes back.
    [queue] = EventQueues.all()
    assert FakeEventSource.receive_events(queue) == {:ok, []}
  end

  test "S62 the event log: one that can't be handled is one line, however often it comes", ctx do
    FakeProvider.fail([call: :get_instance], "RequestLimitExceeded")
    arrive([event("i-1")])
    at("15:01")
    arrive([])

    assert [line] = log(ctx.main)
    assert %{outcome: :failed, deliveries: 2} = line
    assert line.note =~ "RequestLimitExceeded. The event stays in the queue"
    assert {line.received_at, line.last_received_at} == {utc("15:00"), utc("15:01")}

    FakeProvider.recover()
    FakeEventSource.fail_deletes("AccessDenied")
    at("15:02")
    arrive([])
    assert [%{outcome: :failed, deliveries: 3, note: note}] = log(ctx.main)
    assert note =~ "couldn't be deleted from the queue, so it comes again: AccessDenied."

    FakeEventSource.recover()
    at("15:03")
    arrive([])
    assert [%{outcome: :read, deliveries: 4}] = log(ctx.main)
  end

  test "S62 the event log: a central queue's events go to the account they are about", ctx do
    FakeEventSource.send_events("queue", [
      event("i-lab", ref: "222222222222"),
      event("i-9", ref: "999999999999"),
      %Event{receipt: "", message_id: "", kind: :other}
    ])

    assert {:ok, 3} = Events.handle_batch(queue())
    assert [%{instance_id: "i-lab"}] = log(ctx.lab)
    assert log(ctx.main) == []

    AccountSwitch.off(ctx.lab)
    FakeEventSource.send_events("queue", [event("i-lab", ref: "222222222222")])
    assert {:ok, 1} = Events.handle_batch(queue())
    assert [_one] = log(ctx.lab)
  end

  test "S62 the event log: kept for as many days as the settings say", %{main: main} do
    put_setting(:event_log_days, 2)
    arrive([event("i-1")])
    FakeClock.advance(hour: 47)
    Tick.tidy()
    assert [_still] = log(main)

    # An account that is off has no worker, and its log is tidied all the same.
    AccountSwitch.off(main)
    FakeClock.advance(hour: 2)
    Tick.tidy()
    assert log(main) == []
  end

  test "S62 the event log: the days count from when a message last came", %{main: main} do
    put_setting(:event_log_days, 2)
    FakeProvider.fail([call: :get_instance], "RequestLimitExceeded")
    arrive([event("i-1")])
    FakeClock.advance(hour: 47)
    arrive([])
    FakeClock.advance(hour: 47)
    Tick.tidy()
    assert [%{deliveries: 2}] = log(main)
  end

  test "S62 the event log: a log that can't be written doesn't hold up the events", ctx do
    FakeProvider.change_instance("i-1", state: :running)
    assert EventLog.record(ctx.main, %{event("i-1") | kind: :unknown}, :read, "-") == :error

    arrive([event("i-1")])
    assert [_line] = log(ctx.main)
  end

  test "S62 the event log: a very long message is cut", %{main: main} do
    arrive([
      %Event{receipt: "", message_id: "", kind: :other, detail: String.duplicate("a", 9999)}
    ])

    assert [%{detail: detail}] = log(main)
    assert String.length(detail) == 500
    assert EventLog.count_after(main.id, 0) == 1
  end
end
