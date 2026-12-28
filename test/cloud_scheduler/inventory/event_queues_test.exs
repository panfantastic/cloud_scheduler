defmodule CloudScheduler.Inventory.EventQueuesTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Inventory, Tick}
  alias CloudScheduler.Inventory.{EventListener, EventListeners, EventQueues, Events}

  @moduletag :capture_log

  @west_1 "arn:aws:sqs:eu-west-1:111111111111:scheduler"
  @west_2 "arn:aws:sqs:eu-west-2:111111111111:scheduler"

  defp arns, do: Enum.map(EventQueues.all(), & &1.arn)

  defp status(account, region \\ "eu-west-1") do
    Inventory.get_account!(account.id, load: [:region_statuses]).region_statuses
    |> Enum.find(&(&1.region == region))
  end

  defp arrives(arn, id, ref \\ "111111111111") do
    FakeProvider.change_instance(id, state: :running)
    FakeEventSource.send_events(arn, [FakeEventSource.event(ref, "eu-west-1", id)])
  end

  # The listeners work by themselves, and tell everyone when something has changed.
  defp wait_for(done?) do
    unless done?.() do
      assert_receive :inventory_changed, 5_000
      wait_for(done?)
    end
  end

  test "S53 an account's queue: its ARN comes from the account, the region and the name" do
    put_setting(:event_queue_arns, ["arn:aws:sqs:us-east-1:333333333333:central"])
    account(event_queue_name: "scheduler", regions: ["eu-west-1", "eu-west-2"])
    account(name: "Polled", account_ref: "222222222222")

    account(
      name: "Gov",
      account_ref: "444444444444",
      role_arn: "arn:aws-us-gov:iam::444444444444:role/scheduler",
      regions: ["us-gov-west-1"],
      event_queue_name: "events.fifo"
    )

    assert Enum.sort(arns()) == [
             "arn:aws-us-gov:sqs:us-gov-west-1:444444444444:events.fifo",
             @west_1,
             @west_2,
             "arn:aws:sqs:us-east-1:333333333333:central"
           ]
  end

  test "a queue name is a name" do
    for bad <- [
          @west_1,
          "https://sqs.eu-west-1.amazonaws.com/1/a",
          "a b",
          String.duplicate("a", 81)
        ] do
      assert_raise Ash.Error.Invalid, ~r/only the queue's name/, fn ->
        account(event_queue_name: bad)
      end
    end

    assert account(event_queue_name: "").event_queue_name == nil
  end

  test "S53 an account's queue: read without a restart once it has a name" do
    Inventory.subscribe()
    account(event_queue_name: "scheduler")
    lab = account(name: "Lab", account_ref: "222222222222")
    cloud_instance("i-1")
    cloud_instance("i-2")
    cloud_instance("i-lab", account_ref: "222222222222")
    Tick.start()
    before = length(FakeProvider.calls())

    start_supervised!(EventListeners)
    FakeProvider.change_instance("i-2", state: :running)
    arrives(@west_1, "i-1")
    wait_for(fn -> seen("i-1").observed_state == :running end)
    assert seen("i-2").observed_state == :stopped

    assert Enum.all?(
             Enum.drop(FakeProvider.calls(), before),
             &match?(%{call: :get_instance, instance_id: "i-1"}, &1)
           )

    arrives("arn:aws:sqs:eu-west-1:222222222222:lab-events", "i-lab", "222222222222")
    Inventory.update_account!(lab, %{event_queue_name: "lab-events"})
    wait_for(fn -> seen("i-lab").observed_state == :running end)
  end

  test "a central queue has a listener that belongs to no account" do
    Inventory.subscribe()
    put_setting(:event_queue_arns, ["arn:aws:sqs:eu-west-1:333333333333:central"])
    account(event_queue_name: "scheduler")
    cloud_instance("i-1")
    cloud_instance("i-2")
    Tick.start()
    start_supervised!({EventListeners, of: :central})
    for id <- ["i-1", "i-2"], do: FakeProvider.change_instance(id, state: :running)
    arrives(@west_1, "i-2")
    arrives("arn:aws:sqs:eu-west-1:333333333333:central", "i-1")
    wait_for(fn -> seen("i-1").observed_state == :running end)
    assert seen("i-2").observed_state == :stopped
  end

  test "S53 an account's queue: no longer read when its name, region or account's queue goes" do
    account = account(event_queue_name: "scheduler", regions: ["eu-west-1", "eu-west-2"])
    [first, second] = EventQueues.all()
    assert {:ok, 0} = EventListener.turn(first)

    account = Inventory.update_account!(account, %{regions: ["eu-west-1"]})
    assert :over = EventListener.turn(second)
    assert {:ok, 0} = EventListener.turn(first)

    account = Inventory.update_account!(account, %{event_queue_name: "other"})
    assert :over = EventListener.turn(first)

    [renamed] = EventQueues.all()
    Inventory.update_account!(account, %{event_queue_name: nil})
    assert :over = EventListener.turn(renamed)
  end

  test "S53 an account's queue: read with the role the account has now" do
    account = account(event_queue_name: "scheduler")
    [queue] = EventQueues.all()
    role = "arn:aws:iam::111111111111:role/new"
    Inventory.update_account!(account, %{role_arn: role})
    assert EventQueues.current(queue).account.role_arn == role
  end

  test "an account's queue only speaks for that account" do
    account(event_queue_name: "scheduler")
    lab = account(name: "Lab", account_ref: "222222222222")
    cloud_instance("i-lab", account_ref: "222222222222")
    Tick.start()
    [queue] = EventQueues.all()

    arrives(@west_1, "i-lab", "222222222222")
    assert {:ok, 1} = Events.handle_batch(queue)
    assert seen("i-lab").observed_state == :stopped
    assert status(lab).last_event_at == nil
    assert {:ok, []} = FakeEventSource.receive_events(queue)
  end

  test "S54 a queue can't be read: said for that region only, and polling carries on" do
    account = account(event_queue_name: "scheduler", regions: ["eu-west-1", "eu-west-2"])
    cloud_instance("i-1")
    Tick.start()
    [first, second] = EventQueues.all()
    FakeEventSource.fail("QueueDoesNotExist", @west_1)

    assert {:error, "QueueDoesNotExist"} = EventListener.turn(first)
    assert {:ok, 0} = EventListener.turn(second)
    assert %{queue_error: "QueueDoesNotExist", last_error: nil} = status(account)
    assert status(account, "eu-west-2").queue_error == nil

    FakeProvider.change_instance("i-1", state: :running)
    FakeClock.advance(minute: 7)
    Tick.run()
    assert seen("i-1").observed_state == :running
    assert %{queue_error: "QueueDoesNotExist", last_error: nil} = status(account)

    FakeEventSource.recover()
    assert {:ok, 0} = EventListener.turn(first)
    assert status(account).queue_error == nil
  end

  test "S54 a queue can't be read: nor emptied, and then its repeats don't hold off polling" do
    account = account(event_queue_name: "scheduler")
    cloud_instance("i-1")
    cloud_instance("i-2")
    Tick.start()
    [queue] = EventQueues.all()
    FakeEventSource.fail_deletes("AccessDenied")
    arrives(@west_1, "i-1")
    FakeProvider.change_instance("i-2", state: :running)

    for _minute <- 1..7 do
      FakeClock.advance(minute: 1)
      assert {:error, "Can't delete from it: AccessDenied"} = EventListener.turn(queue)
    end

    assert seen("i-1").observed_state == :running

    assert %{queue_error: "Can't delete from it: AccessDenied", last_event_at: nil} =
             status(account)

    Tick.run()
    assert seen("i-2").observed_state == :running

    FakeEventSource.recover()
    assert {:ok, 1} = EventListener.turn(queue)
    assert %{queue_error: nil, last_event_at: %DateTime{}} = status(account)
  end

  test "S54 a queue can't be read: a region that has never been polled is still due" do
    account = account(event_queue_name: "scheduler")
    cloud_instance("i-1")
    [queue] = EventQueues.all()
    FakeEventSource.fail("AccessDenied")
    EventListener.turn(queue)
    assert status(account).queue_error == "AccessDenied"

    Tick.run()
    assert seen("i-1")
  end
end
