defmodule CloudSchedulerWeb.MetricsTest do
  use CloudSchedulerWeb.ConnCase

  import ExUnit.CaptureLog

  alias CloudScheduler.{Clock, FakeClock, FakeEventSource, FakeNotifier, FakeProvider}
  alias CloudScheduler.{Metrics, Notifier, Scheduling, Tick}
  alias CloudScheduler.Inventory.{AccountSwitch, EventListener, EventQueues, Events, Poller}

  @moduletag :capture_log

  @main ~s(account="Main",account_id="111111111111")
  @region ~s(#{@main},region="eu-west-1")

  setup do
    start_supervised!(Metrics)
    :ok
  end

  defp ask(method \\ :get, path \\ "/metrics"),
    do: method |> Plug.Test.conn(path) |> CloudSchedulerWeb.MetricsServer.call([])

  # The value of one line, such as `cloud_scheduler_instances{...}`.
  defp value(series) do
    line = ask().resp_body |> String.split("\n") |> Enum.find(&String.starts_with?(&1, series))
    line && line |> String.replace_prefix(series <> " ", "") |> Float.parse() |> elem(0)
  end

  defp turn_on(id, args \\ %{minutes: 60}) do
    Scheduling.start_run!(seen(id).id, args, actor: user())
    Tick.run()
    FakeProvider.change_instance(id, state: :running)
    Poller.poll_all()
  end

  test "S89 metrics: totals of the instances, for each account and region" do
    account()
    for id <- ["i-1", "i-2", "i-3"], do: cloud_instance(id)
    cloud_instance("i-other", tags: %{"InstanceScheduler" => nil}, state: :running)
    Poller.poll_all()
    turn_on("i-1", %{stop_mode: :indefinite})
    turn_on("i-2")
    CloudScheduler.Inventory.lock_instance!(seen("i-2").id, actor: user())

    assert value(~s(cloud_scheduler_instances{#{@region},state="running"})) == 2
    assert value(~s(cloud_scheduler_instances{#{@region},state="stopped"})) == 1
    assert value(~s(cloud_scheduler_instances{#{@region},state="stopping"})) == 0
    assert value(~s(cloud_scheduler_instances_locked{#{@region}})) == 1
    assert value(~s(cloud_scheduler_instances_kept_on{#{@region}})) == 1
    assert value(~s(cloud_scheduler_instances_stop_failed{#{@region}})) == 0
    assert value(~s(cloud_scheduler_instances_stop_overdue{#{@region}})) == 0

    # Totals only, and nothing about people.
    refute ask().resp_body =~ "i-1"
    refute ask().resp_body =~ "sam@example.com"
  end

  test "S89 metrics: a start and a stop, and how late each was" do
    account()
    cloud_instance("i-1")
    Poller.poll_all()
    assert value(~s(cloud_scheduler_actions_total{#{@main},action="stop",outcome="done"})) == 0

    turn_on("i-1")
    # The app is off when the stop is due, and comes back two minutes later.
    FakeClock.advance(minute: 62)
    assert value(~s(cloud_scheduler_instances_stop_overdue{#{@region}})) == 1
    Tick.run()
    FakeProvider.change_instance("i-1", state: :stopped)
    Poller.poll_all()

    assert value(~s(cloud_scheduler_instances_stop_overdue{#{@region}})) == 0
    assert value(~s(cloud_scheduler_actions_total{#{@main},action="start",outcome="done"})) == 1
    assert value(~s(cloud_scheduler_actions_total{#{@main},action="stop",outcome="done"})) == 1
    assert value(~s(cloud_scheduler_actions_total{#{@main},action="stop",outcome="failed"})) == 0
    assert value(~s(cloud_scheduler_action_delay_seconds_count{action="stop"})) == 1
    assert value(~s(cloud_scheduler_action_delay_seconds_bucket{action="stop",le="60"})) == 0
    assert value(~s(cloud_scheduler_action_delay_seconds_bucket{action="stop",le="+Inf"})) == 1
    assert value(~s(cloud_scheduler_action_delay_seconds_sum{action="stop"})) >= 60
    assert value(~s(cloud_scheduler_action_delay_seconds_count{action="start"})) == 1
    assert value(~s(cloud_scheduler_action_delay_seconds_bucket{action="start",le="5"})) == 1
  end

  test "S89 metrics: a stop that failed shows until it is put right" do
    account()
    cloud_instance("i-1")
    Poller.poll_all()
    turn_on("i-1")
    FakeProvider.fail([call: :stop], "UnauthorizedOperation")
    Scheduling.stop_run!(seen("i-1").id, actor: user())

    minutes = fn minutes ->
      for _minute <- minutes do
        Tick.run()
        FakeClock.advance(minute: 1)
      end
    end

    minutes.(1..3)
    assert value(~s(cloud_scheduler_instances_stop_overdue{#{@region}})) == 1
    minutes.(4..20)

    assert value(~s(cloud_scheduler_instances_stop_failed{#{@region}})) == 1
    assert value(~s(cloud_scheduler_actions_total{#{@main},action="stop",outcome="failed"})) == 1

    assert value(
             ~s(cloud_scheduler_aws_requests_total{#{@main},operation="stop",outcome="error"})
           ) > 1

    refute value(~s(cloud_scheduler_action_delay_seconds_count{action="stop"})) == 1
    assert value(~s(cloud_scheduler_instances_stop_overdue{#{@region}})) == 0

    # Someone else stops it. The app's own stop was counted already.
    FakeProvider.recover()
    FakeProvider.change_instance("i-1", state: :stopped)
    Poller.poll_all()
    assert value(~s(cloud_scheduler_instances_stop_failed{#{@region}})) == 0
    assert value(~s(cloud_scheduler_actions_total{#{@main},action="stop",outcome="failed"})) == 1
    assert value(~s(cloud_scheduler_actions_total{#{@main},action="stop",outcome="done"})) == 0
  end

  test "S89 metrics: a start that was overtaken, and a dry run" do
    account()
    cloud_instance("i-1")
    cloud_instance("i-2")
    Poller.poll_all()

    FakeProvider.fail([call: :start], "RequestLimitExceeded")
    Scheduling.start_run!(seen("i-1").id, %{minutes: 60}, actor: user())
    Tick.run()
    FakeProvider.recover()
    FakeProvider.change_instance("i-1", tags: %{"InstanceScheduler" => "false"})
    Poller.poll_all()

    assert value(~s(cloud_scheduler_actions_total{#{@main},action="start",outcome="cancelled"})) ==
             1

    put_setting(:power_actions, :dry_run)
    assert value("cloud_scheduler_power_actions_live") == 0
    Scheduling.start_run!(seen("i-2").id, %{minutes: 60}, actor: user())
    Tick.run()

    assert value(~s(cloud_scheduler_actions_total{#{@main},action="start",outcome="dry_run"})) ==
             1

    assert value(~s(cloud_scheduler_action_delay_seconds_count{action="start"})) == 0
  end

  test "S89 metrics: a region that is typed twice is there once" do
    account(regions: ["eu-west-1", "eu-west-1"])
    lines = ask().resp_body |> String.split("\n")
    assert Enum.count(lines, &(&1 =~ "cloud_scheduler_region_error{")) == 1
  end

  test "S89 metrics: when each region was last heard from" do
    account()
    cloud_instance("i-1")
    heard = "cloud_scheduler_region_last_heard_timestamp_seconds{#{@region}}"
    error = "cloud_scheduler_region_error{#{@region}}"
    assert value(heard) == 0

    Poller.poll_all()
    polled = Clock.now() |> DateTime.to_unix()
    assert_in_delta value(heard), polled, 1
    assert value(error) == 0

    FakeClock.advance(minute: 20)
    FakeProvider.fail([call: :list_instances], "RequestLimitExceeded")
    Poller.poll_all()
    assert_in_delta value(heard), polled, 1
    assert value(error) == 1

    # An event whose instance could be read counts as well.
    FakeProvider.recover()
    event_arrives("i-1")
    assert_in_delta value(heard), polled + 20 * 60, 1
  end

  test "S89 metrics: events, and a queue that can't be read" do
    account(event_queue_name: "scheduler")
    cloud_instance("i-1")
    Poller.poll_all()
    [queue] = EventQueues.all()

    at = DateTime.add(Clock.now(), -8)
    assert value(~s(cloud_scheduler_queue_reads_total{queue="#{queue.arn}",outcome="error"})) == 0
    event = FakeEventSource.event("111111111111", "eu-west-1", "i-1", at: at)
    other = FakeEventSource.event("222222222222", "eu-west-1", "i-1", [])
    FakeEventSource.send_events(queue.arn, [event, other])
    EventListener.turn(queue)

    assert value(~s(cloud_scheduler_events_total{#{@main},outcome="read"})) == 1
    assert value(~s(cloud_scheduler_events_total{#{@main},outcome="ignored"})) == 1
    assert value(~s(cloud_scheduler_events_total{#{@main},outcome="failed"})) == 0
    assert value(~s(cloud_scheduler_event_delay_seconds_count)) == 1
    assert value(~s(cloud_scheduler_event_delay_seconds_bucket{le="5"})) == 0
    assert value(~s(cloud_scheduler_event_delay_seconds_bucket{le="10"})) == 1

    assert value(~s(cloud_scheduler_queue_reads_total{queue="#{queue.arn}",outcome="ok"})) == 1
    assert value(~s(cloud_scheduler_queue_reads_total{queue="#{queue.arn}",outcome="error"})) == 0
    assert value(~s(cloud_scheduler_queue_error{#{@region}})) == 0
  end

  test "S89 metrics: events that fail, or can't be used" do
    account(event_queue_name: "scheduler")
    cloud_instance("i-1")
    Poller.poll_all()
    [queue] = EventQueues.all()

    FakeProvider.fail([call: :get_instance], "RequestLimitExceeded")
    event = FakeEventSource.event("111111111111", "eu-west-1", "i-1", [])
    FakeEventSource.send_events(queue.arn, [event])
    Events.handle_batch(queue)
    FakeProvider.recover()
    bad = FakeEventSource.event("111111111111", "eu-west-1", "", [])
    FakeEventSource.send_events("another", [bad])
    Events.handle_batch(%{queue | arn: "another"})

    assert value(~s(cloud_scheduler_events_total{#{@main},outcome="failed"})) == 1
    assert value(~s(cloud_scheduler_events_total{#{@main},outcome="dropped"})) == 1
    assert value(~s(cloud_scheduler_events_total{#{@main},outcome="read"})) == 0
    assert value(~s(cloud_scheduler_event_delay_seconds_count)) == 0
  end

  test "S89 metrics: an event for an account that the app doesn't have" do
    account()
    other = FakeEventSource.event("222222222222", "eu-west-1", "i-1", [])
    FakeEventSource.send_events("central", [other])
    {:ok, 1} = Events.handle_batch(queue("central"))

    assert value(~s(cloud_scheduler_events_total{account="",account_id="",outcome="ignored"})) ==
             1

    refute ask().resp_body =~ "222222222222"
  end

  test "S89 metrics: messages to Slack, also when Slack never answers" do
    account(specific_slack_channel: "#ops")
    cloud_instance("i-1")
    Poller.poll_all()
    assert value(~s(cloud_scheduler_slack_messages_total{to="user",outcome="failed"})) == 0

    turn_on("i-1", %{minutes: 14})
    assert value(~s(cloud_scheduler_slack_messages_total{to="channel",outcome="sent"})) == 1

    FakeNotifier.fail("channel_not_found")
    {:error, _why} = Notifier.send_message({:user, "sam@example.com"}, "Hello")
    assert value(~s(cloud_scheduler_slack_messages_total{to="user",outcome="failed"})) == 1

    put_setting(:notifier, NotThere)
    catch_error(Notifier.send_message({:user, "sam@example.com"}, "Hello"))
    assert value(~s(cloud_scheduler_slack_messages_total{to="user",outcome="failed"})) == 2
    put_setting(:notifier, FakeNotifier)
    FakeNotifier.recover()

    put_setting(:warn_limit_ms, 50)
    FakeNotifier.hang()
    Scheduling.extend_run!(seen("i-1").id, -2, actor: user())
    Tick.run()
    assert value(~s(cloud_scheduler_slack_messages_total{to="channel",outcome="failed"})) == 1
  end

  test "S89 metrics: an account that is off has none, except its counts", _ctx do
    account = account()
    cloud_instance("i-1")
    Poller.poll_all()
    AccountSwitch.off(account)
    assert value(~s(cloud_scheduler_instances{#{@region},state="stopped"})) == nil
    assert value(~s(cloud_scheduler_region_error{#{@region}})) == nil

    assert value(
             ~s(cloud_scheduler_aws_requests_total{#{@main},operation="list_instances",outcome="ok"})
           ) == 1
  end

  test "S89 metrics: a name can't break the format" do
    account(name: "A \"b\" \\ c\nd")
    assert ask().resp_body =~ ~S(account="A \"b\" \\ c\nd",account_id="111111111111")
  end

  test "S89 metrics: the app itself, and the pages", %{conn: conn} do
    conn |> signed_in() |> get("/") |> html_response(200)
    version = Application.spec(:cloud_scheduler, :vsn)
    assert value(~s(cloud_scheduler_build_info{version="#{version}"})) == 1
    assert value("cloud_scheduler_power_actions_live") == 1
    assert value("cloud_scheduler_memory_bytes") > 1_000_000
    assert value("cloud_scheduler_start_time_seconds") > 1_700_000_000
    assert value(~s(cloud_scheduler_http_request_duration_seconds_count{status="2xx"})) == 1
    assert value("cloud_scheduler_database_query_duration_seconds_count") > 1
  end

  test "S89 metrics: every line is as Prometheus wants it" do
    account()
    cloud_instance("i-1")
    Poller.poll_all()
    conn = ask()
    assert conn.status == 200

    assert Plug.Conn.get_resp_header(conn, "content-type") == [
             "text/plain; version=0.0.4; charset=utf-8"
           ]

    assert String.ends_with?(conn.resp_body, "\n")
    lines = String.split(conn.resp_body, "\n", trim: true)
    label = ~S{[a-z_]+="(\\.|[^"\\])*"}

    for line <- lines do
      assert line =~ ~r/^# HELP [a-z_]+ .+$/ or
               line =~ ~r/^# TYPE [a-z_]+ (counter|gauge|histogram)$/ or
               line =~ ~r/^[a-z_]+(\{#{label}(,#{label})*\})? [0-9.e+-]+$/,
             line
    end

    names = for "# TYPE " <> rest <- lines, do: rest |> String.split() |> hd()
    assert names == Enum.uniq(names)
    series = for line <- lines, not String.starts_with?(line, "#"), do: String.split(line, "} ")
    assert length(series) == length(Enum.uniq_by(series, &hd/1))
  end

  test "S89 metrics: nothing else is there, and no other port has them", %{conn: conn} do
    assert ask(:get, "/").status == 404
    assert ask(:post, "/metrics").status == 404
    assert ask(:get, "/accounts").status == 404
    assert conn |> signed_in() |> get("/metrics") |> response(404)
  end

  test "S89 metrics: a database that can't be read is an error, not zeros" do
    CloudScheduler.Repo.query!("ALTER TABLE cloud_accounts RENAME TO gone")
    conn = ask()
    assert conn.status == 503
    refute conn.resp_body =~ "cloud_scheduler_"
  end

  test "S89 metrics: off unless there is a port, and a port in use doesn't stop the app" do
    off = CloudScheduler.Application.children(nil)
    refute Metrics in off
    refute Enum.any?(off, &match?({CloudSchedulerWeb.MetricsServer, _address}, &1))

    {:ok, taken} = :gen_tcp.listen(0, ip: {127, 0, 0, 1})
    {:ok, port} = :inet.port(taken)
    on = CloudScheduler.Application.children(ip: {127, 0, 0, 1}, port: port)
    assert Metrics in on
    # The pages come first, so that a mistake can't take their port.
    assert [CloudSchedulerWeb.Endpoint, server] = Enum.take(on, -2)

    log = capture_log(fn -> assert {:ok, :undefined} = start_supervised(server) end)
    assert log =~ "METRICS_PORT"

    :gen_tcp.close(taken)
    start_supervised!(server |> Supervisor.child_spec(id: :again))
    {:ok, reply} = :httpc.request(:get, {~c"http://127.0.0.1:#{port}/metrics", []}, [], [])
    assert {{_http, 200, _ok}, _headers, body} = reply
    assert to_string(body) =~ "cloud_scheduler_build_info"
  end
end
