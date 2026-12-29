defmodule CloudScheduler.Inventory.DifferencesTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Inventory, Scheduling, Tick}
  alias CloudScheduler.Inventory.{AccountSwitch, EventListener, EventQueues, Poller}

  @moduletag :capture_log
  @unmanaged %{"InstanceScheduler" => "false"}
  @managed %{"InstanceScheduler" => "true"}

  setup do
    main = account(event_queue_name: "scheduler")
    cloud_instance("i-1", state: :running)
    cloud_instance("i-off")
    cloud_instance("i-other", tags: @unmanaged, state: :running)
    at("15:00")
    Tick.start()
    at("15:07")
    {:ok, main: main}
  end

  defp poll, do: Poller.poll_all()
  defp log(account), do: Inventory.list_events!(account.id)

  defp lines(account),
    do: for(line <- log(account), do: {line.instance_id, line.kind, line.source})

  test "S67 what a poll finds: the first look at a region, and one without news, add nothing",
       %{main: main} do
    poll()
    assert log(main) == []
  end

  test "S67 what a poll finds: new instances, managed or not", %{main: main} do
    cloud_instance("i-new", tags: @managed, state: :running)
    cloud_instance("i-new-off", tags: @managed)
    cloud_instance("i-new-other", tags: @unmanaged, state: :running)
    poll()
    poll()

    assert Enum.sort(lines(main)) == [
             {"i-new", :found, :poll},
             {"i-new-off", :found, :poll},
             {"i-new-other", :found, :poll}
           ]

    lines = Map.new(log(main), &{&1.instance_id, &1})
    assert %{detail: "running", region: "eu-west-1", happened_at: nil} = lines["i-new"]
    assert lines["i-new"].not_before == utc("15:00")
    assert lines["i-new"].received_at == utc("15:07")
    assert lines["i-new"].note =~ "gave it a stop time"
    assert lines["i-new-off"].note =~ "It is managed"
    assert lines["i-new-other"].note =~ "isn't managed, so the app leaves it alone"
  end

  test "S67 what a poll finds: terminated instances, once, managed or not", %{main: main} do
    FakeProvider.change_instance("i-1", state: :terminated)
    FakeProvider.remove_instance("i-other")
    poll()
    FakeProvider.remove_instance("i-1")
    poll()

    assert Enum.sort(lines(main)) ==
             [{"i-1", :terminated, :poll}, {"i-other", :terminated, :poll}]

    assert [managed, other] = Enum.sort_by(log(main), & &1.instance_id)
    assert managed.note =~ "ended its run"
    assert other.note =~ "Nothing"
  end

  test "S67 what a poll finds: starts and stops that the app didn't ask for", %{main: main} do
    FakeProvider.change_instance("i-1", state: :stopping)
    FakeProvider.change_instance("i-off", state: :pending)
    FakeProvider.change_instance("i-other", state: :stopped)
    poll()
    FakeProvider.change_instance("i-1", state: :stopped)
    FakeProvider.change_instance("i-off", state: :running)
    poll()

    # The unmanaged one is nobody's business.
    assert Enum.sort(lines(main)) == [{"i-1", :stopped, :poll}, {"i-off", :started, :poll}]
    assert [stopped, started] = Enum.sort_by(log(main), & &1.instance_id)
    assert stopped.note =~ "ended its run"
    assert started.note =~ "gave it a stop time"
  end

  test "S67 what a poll finds: not what the app did itself", %{main: main} do
    schedule("i-off", cron: "10 15 * * *", run_minutes: 30, timezone: "Etc/UTC")
    Scheduling.stop_run!(seen("i-1").id, actor: user())
    tick_until("15:45")
    poll()
    assert sent(:start) != []
    assert length(sent(:stop)) == 2
    assert log(main) == []
  end

  test "S67 what a poll finds: a start that AWS shows after the app gave up on it is its own",
       %{main: main} do
    FakeProvider.lag(:start, 20)
    Scheduling.start_run!(seen("i-off").id, actor: user())
    tick_until("15:35")
    poll()
    assert %{observed_state: :running} = seen("i-off")
    assert log(main) == []

    # Someone else's, long after that.
    FakeProvider.change_instance("i-off", state: :stopped)
    poll()
    at("18:00")
    poll()
    at("18:07")
    FakeProvider.change_instance("i-off", state: :running)
    poll()
    assert [{"i-off", :started, :poll}, {"i-off", :stopped, :poll}] = lines(main)
  end

  test "S67 what a poll finds: a stop that was on its way when the account was switched off",
       %{main: main} do
    FakeProvider.lag(:stop, 5)
    Scheduling.stop_run!(seen("i-1").id, actor: user())
    AccountSwitch.off(main)
    at("15:20")
    Inventory.set_account_status!(Inventory.get_account!(main.id), :on)
    poll()
    assert %{observed_state: :stopped} = seen("i-1")
    assert log(main) == []
  end

  test "S67 what a poll finds: a stop outside the app just before its own", %{main: main} do
    FakeProvider.change_instance("i-1", state: :stopping)
    Scheduling.stop_run!(seen("i-1").id, actor: user())
    assert [{"i-1", :stopped, :app}] = lines(main)
    FakeProvider.change_instance("i-1", state: :stopped)
    tick_until("15:09")
    poll()
    assert [%{note: "The app ends its run once it is off."}] = log(main)
    assert FakeProvider.calls(:stop) == []
  end

  test "S67 what a poll finds: a poll that fails is no look", %{main: main} do
    lab = account(name: "Lab", account_ref: "222222222222")
    cloud_instance("i-lab", account_ref: "222222222222")
    FakeProvider.fail([call: :list_instances], "RequestLimitExceeded")
    poll()
    FakeProvider.recover()
    cloud_instance("i-new")
    at("15:14")
    poll()
    assert log(lab) == []
    assert [%{instance_id: "i-new", not_before: before}] = log(main)
    assert before == utc("15:00")
  end

  test "S67 what a poll finds: nothing that an event has already told", %{main: main} do
    FakeProvider.change_instance("i-1", state: :stopped)
    cloud_instance("i-new", tags: @managed)
    [queue] = EventQueues.all()

    FakeEventSource.send_events(
      queue.arn,
      for(id <- ["i-1", "i-new"], do: FakeEventSource.event("111111111111", "eu-west-1", id, []))
    )

    EventListener.turn(queue)
    poll()
    assert Enum.map(log(main), & &1.source) == [:event, :event]
  end

  test "S67 what a poll finds: also when the app looks before it starts one", %{main: main} do
    FakeProvider.change_instance("i-off", state: :terminated)
    Scheduling.start_run(seen("i-off").id, actor: user())
    assert [{"i-off", :terminated, :app}] = lines(main)
    poll()
    assert [_one] = log(main)
  end
end
