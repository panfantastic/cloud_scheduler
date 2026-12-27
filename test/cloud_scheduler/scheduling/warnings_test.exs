defmodule CloudScheduler.Scheduling.WarningsTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Inventory, Scheduling, Tick}

  @moduletag :capture_log

  setup do
    account(slack_tag_key: "slack", default_slack_channel: "ops")
    at("08:58")
    cloud_instance("i-1", tags: %{"Name" => "web-1", "slack" => "team-web"})
    Tick.start()
    {:ok, user: user()}
  end

  defp start(user, params), do: Scheduling.start_run!(seen("i-1").id, params, actor: user)

  # Who was warned and when, such as `{"12:45", {:channel, "ops"}}`.
  defp warned do
    for %{at: at, target: target} <- FakeNotifier.messages(),
        do: {Calendar.strftime(at, "%H:%M"), target}
  end

  defp tried, do: for(%{target: target} <- FakeNotifier.attempts(), do: target)

  test "S1 example day: extended by a user, who is warned", %{user: user} do
    schedule("i-1", timezone: "Africa/Abidjan")
    tick_until("10:00")
    assert open_run("i-1").stop_at == utc("12:00")
    Scheduling.extend_run!(seen("i-1").id, 60, actor: user)

    tick_until("13:05")
    assert warned() == [{"12:45", {:user, "sam@example.com"}}]
    assert sent(:stop) == ["13:00"]

    [%{message: message}] = FakeNotifier.messages()
    assert message =~ "web-1"
    assert message =~ "13:00 (Africa/Abidjan)"
    assert message =~ "/instances/#{seen("i-1").id}"

    FakeClock.set(~U[2026-01-06 09:00:00Z])
    Tick.run()
    assert open_run("i-1").stop_at == ~U[2026-01-06 12:00:00.000000Z]
  end

  test "S18 warning order: the tag's channel, then the default" do
    cloud_instance("i-2")
    Inventory.Poller.poll_all()
    for id <- ["i-1", "i-2"], do: schedule(id, run_minutes: 60)
    tick_until("10:01")

    assert Enum.sort(warned()) == [
             {"09:45", {:channel, "ops"}},
             {"09:45", {:channel, "team-web"}}
           ]
  end

  test "S18 warning order: the next one is tried when one fails", %{user: user} do
    start(user, %{minutes: 60})
    FakeNotifier.fail("no", &(&1 != {:channel, "ops"}))
    tick_until("09:57")

    assert tried() == [{:user, "sam@example.com"}, {:channel, "team-web"}, {:channel, "ops"}]
    assert open_run("i-1").warn_error == nil
  end

  test "S19 Slack down: the stop is on time, and the run says nobody was warned", %{user: user} do
    start(user, %{minutes: 60})
    FakeNotifier.fail("invalid_auth")
    tick_until("09:50")
    assert open_run("i-1").warn_error =~ "invalid_auth"
    tick_until("10:05")
    assert sent(:stop) == ["09:58"]
  end

  test "S19 Slack down: it is tried again until it works", %{user: user} do
    start(user, %{minutes: 60})
    FakeNotifier.fail("invalid_auth")
    tick_until("09:50")
    FakeNotifier.recover()
    tick_until("09:57")
    assert warned() == [{"09:51", {:user, "sam@example.com"}}]
    assert open_run("i-1").warn_error == nil
  end

  test "S19 Slack down: a Slack that never answers holds nothing up", %{user: user} do
    put_setting(:warn_limit_ms, 50)
    cloud_instance("i-2")
    Inventory.Poller.poll_all()
    start(user, %{minutes: 60})
    Scheduling.start_run!(seen("i-2").id, %{minutes: 70}, actor: user)
    FakeNotifier.hang()
    log = ExUnit.CaptureLog.capture_log(fn -> tick_until("10:00") end)
    assert log =~ "Slack didn't answer in time"
    assert sent(:stop) == ["09:58"]
    assert open_run("i-2").warn_error =~ "didn't answer"
  end

  test "a stop that was set less than 15 minutes ahead gets no warning", %{user: user} do
    start(user, %{minutes: 14})
    tick_until("09:20")
    assert sent(:stop) == ["09:12"]
    assert tried() == []

    start(user, %{minutes: 60})
    tick_until("10:00")
    Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: utc("10:10")}, actor: user)
    tick_until("10:15")
    assert tried() == []
  end

  test "a stop that is moved is warned about again, and one never set isn't", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:50")
    Scheduling.extend_run!(seen("i-1").id, 60, actor: user("alex@example.com"))
    tick_until("10:50")

    assert warned() == [
             {"09:43", {:user, "sam@example.com"}},
             {"10:43", {:user, "alex@example.com"}}
           ]

    Scheduling.set_stop_time!(seen("i-1").id, %{stop_mode: :indefinite}, actor: user)
    tick_until("13:00")
    assert length(warned()) == 2
  end

  test "with nobody to send to, the run says so" do
    account(name: "Bare", account_ref: "222222222222")
    cloud_instance("i-3", account_ref: "222222222222")
    Inventory.Poller.poll_all()
    schedule("i-3", run_minutes: 60)
    tick_until("09:50")
    assert tried() == []
    assert open_run("i-3").warn_error =~ "no Slack channel"
  end

  test "S21 dry run: the warning is only logged", %{user: user} do
    put_setting(:power_actions, :dry_run)
    # Tests log only warnings otherwise.
    Logger.put_module_level(CloudScheduler.Scheduling.Warnings, :info)
    on_exit(fn -> Logger.delete_module_level(CloudScheduler.Scheduling.Warnings) end)
    cloud_instance("i-4", state: :running)
    Inventory.Poller.poll_all()
    Scheduling.set_stop_time!(seen("i-4").id, %{stop_at: utc("10:00")}, actor: user)

    log = ExUnit.CaptureLog.capture_log([level: :info], fn -> tick_until("09:59") end)
    assert log =~ "Dry run: would warn"
    assert length(String.split(log, "Dry run: would warn")) == 2
    assert tried() == []
  end

  test "without a token there are no warnings", %{user: user} do
    put_setting(:slack_bot_token, nil)
    start(user, %{minutes: 60})
    tick_until("09:57")
    assert tried() == []
    assert open_run("i-1").warn_error == nil
  end

  test "the schedule's time zone is used, also when it has gone", %{user: user} do
    schedule("i-1", cron: nil, start_at: utc("09:00"), timezone: "Asia/Tokyo", run_minutes: 60)
    tick_until("09:30")
    Scheduling.extend_run!(seen("i-1").id, 60, actor: user)
    tick_until("10:46")
    assert Scheduling.list_schedules!(seen("i-1").id) == []
    assert [%{message: message}] = FakeNotifier.messages()
    assert message =~ "20:00 (Asia/Tokyo)"
  end

  test "a warning that was on its way doesn't count for a stop moved meanwhile", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:40")
    before = open_run("i-1")
    Scheduling.extend_run!(seen("i-1").id, 60, actor: user)
    late = %{warned_at: utc("09:43")}
    assert {:error, _stale} = Scheduling.record_warning(before, before.stop_at, late)
    assert open_run("i-1").warned_at == nil
  end

  test "S19 Slack down: warnings come last, after every stop has been sent" do
    assert List.last(Keyword.keys(Tick.steps())) == :warn
  end
end
