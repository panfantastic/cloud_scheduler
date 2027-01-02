defmodule CloudScheduler.Scheduling.WarningsTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Inventory, Notifier, Repo, Scheduling, Tick}
  alias CloudScheduler.Scheduling.Warnings

  @moduletag :capture_log

  setup do
    put_setting(:channel_tag_key, "slack")
    account(specific_slack_channel: "ops")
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

  defp seen_account(ref), do: Enum.find(Inventory.list_accounts!(), &(&1.account_ref == ref))

  defp tried, do: for(%{target: target} <- FakeNotifier.attempts(), do: target)

  test "S1 example day: extended by a user, and the channel is alerted", %{user: user} do
    schedule("i-1")
    tick_until("10:00")
    assert open_run("i-1").stop_at == utc("12:00")
    Scheduling.extend_run!(seen("i-1").id, 60, actor: user)

    tick_until("13:05")
    assert warned() == [{"12:45", {:channel, "team-web"}}]
    assert sent(:stop) == ["13:00"]

    FakeClock.set(~U[2026-01-06 09:00:00Z])
    Tick.run()
    assert open_run("i-1").stop_at == ~U[2026-01-06 12:00:00.000000Z]
  end

  test "S77 who is alerted: the tag's channel, or else the default, whoever set the stop", ctx do
    cloud_instance("i-2")
    Inventory.Poller.poll_all()
    start(ctx.user, %{minutes: 60})
    Scheduling.start_run!(seen("i-2").id, %{minutes: 60}, actor: ctx.user)
    tick_until("09:57")

    assert Enum.sort(warned()) == [
             {"09:43", {:channel, "ops"}},
             {"09:43", {:channel, "team-web"}}
           ]
  end

  test "S18 warning order: the default channel is tried when the tag's fails", %{user: user} do
    start(user, %{minutes: 60})
    FakeNotifier.fail("no", &(&1 != {:channel, "ops"}))
    tick_until("09:57")

    assert tried() == [{:channel, "team-web"}, {:channel, "ops"}]
    assert open_run("i-1").warn_error == nil
  end

  test "S77 who is alerted: the holder of a lock as well, each at their own time", ctx do
    start(ctx.user, %{minutes: 180})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    CloudScheduler.Accounts.set_warn_minutes!(ctx.user, 60)
    tick_until("11:57")

    assert warned() == [
             {"10:58", {:user, "sam@example.com"}},
             {"11:43", {:channel, "team-web"}}
           ]

    assert open_run("i-1").warn_error == nil
    assert told?("i-1") and dm_error("i-1") == nil
  end

  test "S79 one's own warning time: until they choose, it is the one in the settings",
       ctx do
    put_setting(:warn_minutes, 20)
    start(ctx.user, %{minutes: 60})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    tick_until("09:57")

    assert Enum.sort(warned()) == [
             {"09:38", {:channel, "team-web"}},
             {"09:38", {:user, "sam@example.com"}}
           ]
  end

  test "S79 one's own warning time: only those on offer, and it counts for the next stop", ctx do
    assert {:error, _} = CloudScheduler.Accounts.set_warn_minutes(ctx.user, 7)
    assert {:error, _} = CloudScheduler.Accounts.set_warn_minutes(ctx.user, nil)
    start(ctx.user, %{minutes: 180})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    CloudScheduler.Accounts.set_warn_minutes!(ctx.user, 5)
    tick_until("11:57")

    assert warned() == [{"11:43", {:channel, "team-web"}}, {"11:53", {:user, "sam@example.com"}}]
  end

  test "S77 who is alerted: a lock that changes hands while a message is on its way", ctx do
    alex = user("alex@example.com") |> CloudScheduler.Accounts.set_warn_minutes!(30)
    start(ctx.user, %{minutes: 60})
    tick_until("09:00")
    id = seen("i-1").id
    Inventory.lock_instance!(id, actor: ctx.user)
    tick_until("09:42")

    swap = fn target ->
      if match?({:user, _}, target) and seen("i-1").locked_by_id == ctx.user.id do
        Inventory.unlock_instance!(id, actor: ctx.user)
        Inventory.lock_instance!(id, actor: alex)
      end

      match?({:user, _}, target)
    end

    put_setting(:notifier, __MODULE__.Swapping)
    Application.put_env(:cloud_scheduler, :swap, swap)
    on_exit(fn -> Application.delete_env(:cloud_scheduler, :swap) end)
    tick_until("09:43")

    # Sam's error isn't Alex's, who is told next.
    assert personal_alert("i-1", "alex@example.com") == nil
    put_setting(:notifier, FakeNotifier)
    tick_until("09:44")
    assert {"09:44", {:user, "alex@example.com"}} in warned()
    assert told?("i-1", "alex@example.com")
  end

  defmodule Swapping do
    def notify(target, _message) do
      if Application.fetch_env!(:cloud_scheduler, :swap).(target),
        do: {:error, "sam@example.com isn't on Slack"},
        else: :ok
    end
  end

  test "S77 who is alerted: one that fails holds up neither, and is tried again", ctx do
    start(ctx.user, %{minutes: 60})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    FakeNotifier.fail("sam@example.com isn't on Slack", &match?({:user, _}, &1))
    tick_until("09:45")
    assert warned() == [{"09:43", {:channel, "team-web"}}]
    assert open_run("i-1").warn_error == nil
    assert dm_error("i-1") == "sam@example.com isn't on Slack"

    FakeNotifier.recover()
    tick_until("09:57")
    assert warned() == [{"09:43", {:channel, "team-web"}}, {"09:46", {:user, "sam@example.com"}}]
    assert dm_error("i-1") == nil
  end

  test "S82 a stop nearer than one's own time: they are told at once", ctx do
    CloudScheduler.Accounts.set_warn_minutes!(ctx.user, 120)
    # Sam locks it when the stop is 90 minutes away.
    start(ctx.user, %{minutes: 91})
    tick_until("08:59")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    tick_until("10:28")

    first = [{"09:00", {:user, "sam@example.com"}}, {"10:14", {:channel, "team-web"}}]
    assert warned() == first

    # And then sets a stop that is nearer than two hours.
    Scheduling.extend_run!(seen("i-1").id, 60, actor: ctx.user)
    tick_until("11:28")

    assert warned() ==
             first ++ [{"10:29", {:user, "sam@example.com"}}, {"11:14", {:channel, "team-web"}}]
  end

  test "S82 a stop nearer than one's own time: one that is shorter than the channel's", ctx do
    CloudScheduler.Accounts.set_warn_minutes!(ctx.user, 5)
    start(ctx.user, %{minutes: 12})
    tick_until("08:59")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    tick_until("09:09")
    assert warned() == [{"08:59", {:channel, "team-web"}}, {"09:05", {:user, "sam@example.com"}}]
  end

  test "S82 a stop nearer than one's own time: also when it is nearer than the channel's", ctx do
    CloudScheduler.Accounts.set_warn_minutes!(ctx.user, 60)
    start(ctx.user, %{minutes: 50})
    tick_until("09:40")
    # Locked when the stop is near, and then moved by whoever holds it.
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    tick_until("09:41")
    Scheduling.extend_run!(seen("i-1").id, 2, actor: ctx.user)
    tick_until("09:49")

    assert Enum.sort(warned()) == [
             {"09:33", {:channel, "team-web"}},
             {"09:41", {:user, "sam@example.com"}},
             {"09:42", {:channel, "team-web"}},
             {"09:42", {:user, "sam@example.com"}}
           ]

    # Once each, also for one that an admin moves.
    put_setting(:account_admin_emails, ["boss@example.com"])
    boss = user("boss@example.com")
    id = seen("i-1").id
    Scheduling.set_stop_time!(id, %{stop_at: utc("09:58"), override_lock: true}, actor: boss)
    tick_until("09:57")

    assert [{"09:50", _}, {"09:50", _}] = warned() |> Enum.sort() |> Enum.drop(4)
  end

  test "S82 a stop nearer than one's own time: one in less than a minute", ctx do
    start(ctx.user, %{minutes: 60})
    tick_until("09:00")
    id = seen("i-1").id
    Inventory.lock_instance!(id, actor: ctx.user)
    FakeClock.advance(second: 20)
    soon = DateTime.add(FakeClock.now(), 30)
    Scheduling.set_stop_time!(id, %{stop_at: soon}, actor: ctx.user)
    FakeClock.advance(second: 30)
    Tick.look()
    assert length(sent(:stop)) == 1
    tick_until("09:05")

    # The lock has ended with the stop.
    assert seen("i-1").locked_by_id == nil
    assert [%{target: {:user, "sam@example.com"}, message: message}] = FakeNotifier.messages()
    assert message.title =~ "Your instance web-1 was due to stop at 09:00 today (Dublin time)"
    assert message.text == nil
  end

  test "S82 a stop nearer than one's own time: Slack only works again after the stop", ctx do
    start(ctx.user, %{minutes: 60})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    FakeNotifier.fail("down", &match?({:user, _}, &1))
    tick_until("10:05")
    assert warned() == [{"09:43", {:channel, "team-web"}}]
    FakeNotifier.recover()
    tick_until("10:10")
    assert [_channel, {"10:06", {:user, "sam@example.com"}}] = warned()
    assert {_, "Your instance web-1 was due to stop at 09:58" <> words} = List.last(titles())
    assert words =~ "has now stopped"
  end

  test "S82 a stop nearer than one's own time: it was told before, so not again after", ctx do
    start(ctx.user, %{minutes: 60})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    tick_until("10:10")

    assert Enum.sort(warned()) == [
             {"09:43", {:channel, "team-web"}},
             {"09:43", {:user, "sam@example.com"}}
           ]
  end

  test "S82 a stop nearer than one's own time: a start that took longer than the run", ctx do
    FakeProvider.lag(:start, 8)
    start(ctx.user, %{minutes: 5})
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    tick_until("09:15")
    assert [_one] = sent(:stop)
    assert [{_, {:user, "sam@example.com"}}] = warned()
  end

  test "S82 a stop nearer than one's own time: the app was off when it came near", ctx do
    start(ctx.user, %{minutes: 60})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    tick_until("09:30")
    back_at("09:55")
    assert {"09:55", {:user, "sam@example.com"}} in warned()
  end

  test "S82 a stop nearer than one's own time: locked again, it is told once", ctx do
    CloudScheduler.Accounts.set_warn_minutes!(ctx.user, 120)
    start(ctx.user, %{minutes: 180})
    tick_until("08:59")
    id = seen("i-1").id
    Inventory.lock_instance!(id, actor: ctx.user)
    tick_until("10:00")
    Inventory.unlock_instance!(id, actor: ctx.user)
    Inventory.lock_instance!(id, actor: ctx.user)
    tick_until("11:57")
    assert warned() == [{"09:58", {:user, "sam@example.com"}}, {"11:43", {:channel, "team-web"}}]
  end

  # The app is off until `time`.
  defp back_at(time) do
    at(time)
    Tick.start()
    Tick.run()
  end

  defp titles, do: for(m <- FakeNotifier.messages(), do: {m.target, m.message.title})

  describe "S93 alerts on time: the next look for one is" do
    setup ctx do
      CloudScheduler.Accounts.set_warn_minutes!(ctx.user, 30)
      start(ctx.user, %{minutes: 60})
      tick_until("09:00")
      {:ok, id: seen("i-1").id}
    end

    defp next, do: Warnings.next(FakeClock.now())

    test "when it is due, and at once for one that is due already", ctx do
      assert next() == utc("09:43")
      at("09:42")
      assert next() == utc("09:43")
      Inventory.lock_instance!(ctx.id, actor: ctx.user)
      assert next() == utc("09:42") |> DateTime.add(1)
      Warnings.run(FakeClock.now())
      assert next() == utc("09:43")
      at("09:43")
      Warnings.run(FakeClock.now())
      assert next() == nil
      Scheduling.extend_run!(ctx.id, -5, actor: ctx.user)
      assert next() == utc("09:43") |> DateTime.add(1)
    end

    test "not at once for one that has just failed", ctx do
      at("09:43")
      Inventory.lock_instance!(ctx.id, actor: ctx.user)
      FakeNotifier.fail("down")
      Warnings.run(FakeClock.now())
      assert next() == nil
    end

    test "nothing without a token" do
      at("09:43")
      put_setting(:slack_bot_token, nil)
      assert next() == nil
    end
  end

  test "S93 alerts on time: many that are due together", ctx do
    for n <- 1..40 do
      cloud_instance("i-many-#{n}", state: :running)
    end

    Inventory.Poller.poll_all()

    for n <- 1..40 do
      id = seen("i-many-#{n}").id
      Inventory.lock_instance!(id, actor: ctx.user)
      Scheduling.set_stop_time!(id, %{stop_at: utc("10:00")}, actor: ctx.user)
    end

    tick_until("09:44")
    put_setting(:notifier, __MODULE__.Slow)
    at("09:45")
    {took, _} = :timer.tc(fn -> Warnings.run(FakeClock.now()) end, :millisecond)
    # One after another they would take 8 seconds.
    assert took < 6_000
    by_kind = Enum.frequencies(for {"09:45", {kind, _}} <- warned(), do: kind)
    assert by_kind == %{channel: 40, user: 40}
  end

  defmodule Slow do
    def notify(target, message) do
      Process.sleep(100)
      CloudScheduler.FakeNotifier.notify(target, message)
    end
  end

  describe "S93 alerts on time: an alert that Slack makes wait" do
    setup ctx do
      start(ctx.user, %{minutes: 60})
      tick_until("09:00")
      id = seen("i-1").id
      Inventory.lock_instance!(id, actor: ctx.user)
      at("09:43")
      {:ok, id: id}
    end

    # Each message but the last of so many is refused, and `meanwhile` runs at the first.
    defp busy(times, ms, meanwhile \\ fn -> :ok end) do
      {:ok, left} = Agent.start_link(fn -> times end)
      put_setting(:notifier, __MODULE__.Busy)
      Application.put_env(:cloud_scheduler, :busy, {left, ms, meanwhile})
      on_exit(fn -> Application.delete_env(:cloud_scheduler, :busy) end)
    end

    test "goes again after as long as Slack asks, in the same look" do
      busy(3, 60)
      began = System.monotonic_time(:millisecond)
      Warnings.run(FakeClock.now())
      assert System.monotonic_time(:millisecond) - began >= 60

      assert Enum.sort(warned()) == [
               {"09:43", {:channel, "team-web"}},
               {"09:43", {:user, "sam@example.com"}}
             ]

      assert %{warn_error: nil, warned_at: at} = open_run("i-1")
      assert at == utc("09:43")
      assert dm_error("i-1") == nil
      assert told?("i-1")
    end

    test "says why on the page if it has to wait long" do
      busy(9, 30_000)
      pids = Warnings.start(FakeClock.now())
      Process.sleep(100)
      assert open_run("i-1").warn_error == "ratelimited (team-web)"
      assert dm_error("i-1") == "ratelimited"
      assert Warnings.start(FakeClock.now()) == []
      for pid <- pids, do: Task.Supervisor.terminate_child(CloudScheduler.TaskSupervisor, pid)
    end

    test "isn't sent once the stop is moved", ctx do
      busy(2, 1, fn -> Scheduling.extend_run!(ctx.id, 60, actor: ctx.user) end)
      Warnings.run(FakeClock.now())
      assert warned() == []
    end

    test "isn't sent to someone who has unlocked it", ctx do
      busy(2, 1, fn -> Inventory.unlock_instance!(ctx.id, actor: ctx.user) end)
      Warnings.run(FakeClock.now())
      assert warned() == [{"09:43", {:channel, "team-web"}}]
    end

    test "isn't held up by what can't be saved" do
      disk_full()
      busy(2, 1)
      FakeNotifier.fail("down")
      Warnings.run(FakeClock.now())
      assert warned() == []
      disk_works()
      FakeNotifier.recover()
      Warnings.run(FakeClock.now())
      assert length(warned()) == 2
      assert told?("i-1")
    end
  end

  describe "S94 after the stop time: nothing says that it is about to stop," do
    setup ctx do
      start(ctx.user, %{minutes: 60})
      tick_until("09:00")
      Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
      tick_until("09:42")
      at("09:57")
      :ok
    end

    # The stop is at 09:58. From then on only what has happened is told, and only to Sam.
    defp only_afterwards do
      assert warned() == []
      put_setting(:notifier, FakeNotifier)
      FakeNotifier.recover()
      tick_until("10:05")
      assert [{{:user, "sam@example.com"}, title}] = titles()
      assert title =~ "was due to stop at 09:58"
      assert %{warned_at: nil} = List.first(Scheduling.list_runs!(seen("i-1").id))
    end

    test "when Slack made it wait until then" do
      busy(2, 1, fn -> at("09:58") end)
      Warnings.run(FakeClock.now())
      only_afterwards()
    end

    test "when it is tried again after it failed" do
      FakeNotifier.fail("down")
      Warnings.run(FakeClock.now())
      at("09:58")
      FakeNotifier.recover()
      Warnings.run(FakeClock.now())
      only_afterwards()
    end

    test "when the first channel took until then to fail, and that is the error" do
      put_setting(:notifier, __MODULE__.UntilTheStop)
      Warnings.run(FakeClock.now())

      assert open_run("i-1").warn_error == "down (team-web)"
      assert dm_error("i-1") == nil and not told?("i-1")

      only_afterwards()
    end
  end

  describe "S95 no message:" do
    setup ctx do
      put_setting(:account_admin_emails, ["alex@example.com"])
      start(ctx.user, %{minutes: 60})
      tick_until("09:00")
      Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
      {:ok, admin: user("alex@example.com")}
    end

    test "an admin uses Stop now on someone else's instance, before or after an alert was due",
         ctx do
      FakeNotifier.fail("down")
      tick_until("09:45")
      assert dm_error("i-1") == "down"
      Scheduling.stop_run!(seen("i-1").id, %{override_lock: true}, actor: ctx.admin)
      FakeNotifier.recover()
      tick_until("10:30")
      assert [_one] = sent(:stop)
      assert warned() == []
    end

    test "an admin uses Stop now while an alert is being sent", ctx do
      id = seen("i-1").id
      at("09:43")
      put_setting(:notifier, __MODULE__.Meanwhile)
      stop = fn -> Scheduling.stop_run!(id, %{override_lock: true}, actor: ctx.admin) end
      Application.put_env(:cloud_scheduler, :meanwhile, stop)
      on_exit(fn -> Application.delete_env(:cloud_scheduler, :meanwhile) end)
      Inventory.unlock_instance!(id, actor: ctx.user)
      Warnings.run(FakeClock.now())
      assert warned() == []
    end

    test "a stop fails", ctx do
      FakeProvider.fail([call: :stop], "UnauthorizedOperation")
      tick_until("10:20")
      assert open_run("i-1").status == :stop_failed

      assert Enum.sort(warned()) == [
               {"09:43", {:channel, "team-web"}},
               {"09:43", {:user, ctx.user.email}}
             ]
    end

    test "a start fails", ctx do
      tick_until("10:05")
      before = warned()
      FakeProvider.fail([call: :start], "UnauthorizedOperation")
      start(ctx.user, %{minutes: 60})
      tick_until("11:30")
      assert seen("i-1").power_error != nil
      assert warned() == before
    end
  end

  # Someone does something while the tag's channel is tried.
  defmodule Meanwhile do
    def notify({:channel, "team-web"}, _message) do
      Application.fetch_env!(:cloud_scheduler, :meanwhile).()
      {:error, "down"}
    end

    def notify(target, message), do: CloudScheduler.FakeNotifier.notify(target, message)
  end

  # The time passes while the tag's channel is tried, and while a person is looked for.
  defmodule UntilTheStop do
    import CloudScheduler.Factory

    def notify({:channel, "team-web"}, _message), do: at("09:58") && {:error, "down"}
    def notify({:user, _email}, _message), do: :too_late
    def notify(target, message), do: CloudScheduler.FakeNotifier.notify(target, message)
  end

  @writes [full_run: "UPDATE ON runs", full_person: "INSERT ON personal_alerts"]

  defp disk_full do
    for {name, change} <- @writes do
      Repo.query!(
        "CREATE TRIGGER #{name} BEFORE #{change} BEGIN SELECT RAISE(FAIL, 'disk is full'); END"
      )
    end
  end

  defp disk_works, do: for({name, _change} <- @writes, do: Repo.query!("DROP TRIGGER #{name}"))

  defmodule Busy do
    alias CloudScheduler.FakeNotifier

    def notify(target, message) do
      {left, ms, meanwhile} = Application.fetch_env!(:cloud_scheduler, :busy)

      case Agent.get_and_update(left, &{&1, &1 - 1}) do
        n when n > 0 ->
          Agent.get_and_update(left, fn now -> {meanwhile, now} end).()
          {:busy, ms, "ratelimited"}

        _ ->
          FakeNotifier.notify(target, message)
      end
    end
  end

  test "S93 alerts on time: one that arrived but can't be saved isn't sent again", ctx do
    start(ctx.user, %{minutes: 60})
    tick_until("09:42")

    disk_full()

    at("09:43")
    [pid] = Warnings.start(FakeClock.now())
    ref = Process.monitor(pid)
    Process.sleep(60)
    assert Warnings.start(FakeClock.now()) == []
    assert Warnings.next(FakeClock.now()) == nil
    disk_works()
    assert_receive {:DOWN, ^ref, _, _, _}, 1_000
    assert warned() == [{"09:43", {:channel, "team-web"}}]
    assert open_run("i-1").warned_at == utc("09:43")
  end

  test "S83 off at the stop: it stops at once, and everyone who should know is told", ctx do
    start(ctx.user, %{minutes: 60})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: ctx.user)
    tick_until("09:40")
    back_at("10:30")
    assert sent(:stop) == ["10:30"]
    tick_until("10:35")

    # The lock ended with the stop, and Sam is told all the same.
    assert seen("i-1").locked_by_id == nil
    words = "web-1 was due to stop at 09:58 today (Dublin time) and "

    assert [
             {{:channel, "team-web"}, ^words <> channel_end},
             {{:user, "sam@example.com"}, "Your instance " <> holder_title}
           ] = Enum.sort(titles())

    assert channel_end in ["is stopping now", "has now stopped"]
    assert holder_title == words <> channel_end

    for %{message: message} <- FakeNotifier.messages() do
      assert message.text == "It is late because the scheduler was offline or busy."
      assert {"Open web-1", _url} = message.link
    end
  end

  test "S83 off at the stop: also told about if there was a warning before", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:50")
    back_at("10:30")
    tick_until("10:35")
    assert [{"09:43", _}, {"10:30", {:channel, "team-web"}}] = warned()
  end

  test "S83 off at the stop: nothing is said about one that is hardly late", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:50")
    back_at("09:59")
    tick_until("10:05")
    assert [{"09:43", _}] = warned()
  end

  test "S83 off at the stop: tried again while Slack is down, for an hour", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:40")
    FakeNotifier.fail("down")
    back_at("10:30")
    tick_until("10:40")
    FakeNotifier.recover()
    tick_until("10:45")
    assert [{"10:41", {:channel, "team-web"}}] = warned()

    assert [{_, "web-1 was due to stop at 09:58 today (Dublin time) and has now stopped"}] =
             titles()

    start(user, %{minutes: 60})
    tick_until("10:46")
    FakeNotifier.fail("down")
    back_at("12:00")
    tick_until("13:01")
    FakeNotifier.recover()
    tick_until("13:05")
    assert length(warned()) == 1
  end

  test "S83 off at the stop: nothing is said if someone had stopped it meanwhile", ctx do
    start(ctx.user, %{minutes: 60})
    tick_until("09:40")
    cloud_instance("i-1", state: :stopped, tags: %{"Name" => "web-1", "slack" => "team-web"})
    back_at("10:30")
    tick_until("10:35")
    assert sent(:stop) == []
    assert warned() == []
  end

  test "S83 off at the stop: nor if that is only seen as the stop is sent", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:40")
    cloud_instance("i-1", state: :stopped, tags: %{"Name" => "web-1", "slack" => "team-web"})
    at("10:30")
    Tick.look()
    tick_until("10:35")
    assert sent(:stop) == []
    assert warned() == []
  end

  test "S83 off at the stop: a start that took too long isn't a late stop", %{user: user} do
    FakeProvider.lag(:start, 8)
    start(user, %{minutes: 5})
    tick_until("09:15")
    assert [_one] = sent(:stop)
    assert warned() == []
  end

  test "S83 off at the stop: nothing is said once it is on again", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:40")
    FakeNotifier.fail("down")
    back_at("10:30")
    tick_until("10:35")
    start(user, %{minutes: 60})
    tick_until("10:37")
    FakeNotifier.recover()
    tick_until("10:45")
    assert warned() == []
  end

  test "S83 off at the stop: nothing is said while AWS refuses the stop, or after a user's own",
       %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:40")
    FakeProvider.fail([call: :stop], "UnauthorizedOperation")
    back_at("10:30")
    tick_until("10:50")
    assert open_run("i-1").status == :stop_failed
    FakeProvider.recover()
    FakeProvider.lag(:stop, 3)
    Scheduling.stop_run!(seen("i-1").id, %{}, actor: user)
    tick_until("10:58")
    assert open_run("i-1") == nil
    assert warned() == []
  end

  test "S83 off at the stop: the day, when it wasn't today", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:40")
    FakeClock.set(~U[2026-01-06 09:00:00Z])
    Tick.start()
    Tick.run()
    assert [{_, "web-1 was due to stop at 09:58 yesterday (Dublin time) and " <> _}] = titles()

    start(user, %{stop_at: ~U[2026-01-06 12:00:00Z]})
    Tick.run()
    FakeClock.set(~U[2026-01-09 09:00:00Z])
    Tick.start()
    Tick.run()

    assert {_, "web-1 was due to stop at 12:00 on 6 January (Dublin time) and " <> _} =
             List.last(titles())
  end

  test "S78 the alert: an instance that nobody has locked", %{user: user} do
    tag = %{"Name" => "web-1", "slack" => "team-web", "environment" => "prod", "client" => "acme"}
    cloud_instance("i-1", tags: tag)
    Inventory.Poller.poll_all()
    start(user, %{minutes: 60})
    tick_until("09:50")
    assert [%{message: message}] = FakeNotifier.messages()

    # The region is in Ireland.
    assert %{message | still?: nil} == %Notifier.Message{
             title: "web-1 stops at 09:58 today (Dublin time)",
             link:
               {"Add time to web-1",
                CloudSchedulerWeb.Endpoint.url() <> "/instances/#{seen("i-1").id}"},
             small: "Main account, prod, acme"
           }
  end

  test "S78 the alert: a locked instance, in the channel and to its holder", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: user)
    tick_until("09:50")
    by_target = Map.new(FakeNotifier.messages(), &{&1.target, &1.message})

    assert %{
             title: "web-1 stops at 09:58 today (Dublin time)",
             text: "Locked by Sam. Only Sam or an admin can add time.",
             link: {"Open web-1", _}
           } = by_target[{:channel, "team-web"}]

    assert %{
             title: "Your instance web-1 stops at 09:58 today (Dublin time)",
             text: "You locked it. Only you or an admin can add time.",
             link: {"Add time to web-1", _},
             small: "Main account"
           } = by_target[{:user, "sam@example.com"}]
  end

  test "S78 the alert: a lock from an admin network gets no message, and has no name" do
    admin = user("direct-admin@192.0.2.7")
    start(admin, %{minutes: 60})
    tick_until("09:00")
    Inventory.lock_instance!(seen("i-1").id, actor: admin)
    tick_until("09:57")
    assert [%{target: {:channel, "team-web"}, message: message}] = FakeNotifier.messages()
    assert message.text == "Locked by an admin. Only an admin can add time."
    assert dm_error("i-1") == nil
  end

  test "S78 the alert: the region's own time, and tomorrow when it is after midnight there" do
    account(name: "Tokyo account", account_ref: "222222222222", regions: ["ap-northeast-1"])
    cloud_instance("i-3", account_ref: "222222222222", region: "ap-northeast-1")
    Inventory.update_account!(seen_account("222222222222"), %{specific_slack_channel: "tokyo"})
    Inventory.Poller.poll_all()
    schedule("i-3", cron: "0 14 * * *", run_minutes: 65, timezone: "Europe/London")
    tick_until("14:51")
    assert [%{message: message}] = FakeNotifier.messages()
    assert message.title == "i-3 stops at 00:05 tomorrow (Tokyo time)"
    assert message.small == "Tokyo account"
  end

  test "S78 the alert: the fallback time zone for a region that isn't known", %{user: user} do
    put_setting(:default_timezone, "Etc/UTC")
    account(account_ref: "222222222222", regions: ["xx-new-1"], specific_slack_channel: "x")
    cloud_instance("i-3", account_ref: "222222222222", region: "xx-new-1")
    Inventory.Poller.poll_all()
    Scheduling.start_run!(seen("i-3").id, %{minutes: 60}, actor: user)
    tick_until("09:50")
    assert [%{message: %{title: "i-3 stops at 09:58 today (UTC)"}}] = FakeNotifier.messages()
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
    assert warned() == [{"09:51", {:channel, "team-web"}}]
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

  test "S77 who is alerted: the channel hears of a stop that is set for soon", %{user: user} do
    start(user, %{minutes: 14})
    tick_until("09:20")
    assert sent(:stop) == ["09:12"]
    assert warned() == [{"08:59", {:channel, "team-web"}}]
  end

  test "a stop that is moved is alerted again, and one never set isn't", %{user: user} do
    start(user, %{minutes: 60})
    tick_until("09:50")
    Scheduling.extend_run!(seen("i-1").id, 60, actor: user("alex@example.com"))
    tick_until("10:50")

    assert warned() == [{"09:43", {:channel, "team-web"}}, {"10:43", {:channel, "team-web"}}]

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
    Logger.put_module_level(CloudScheduler.Scheduling.AlertDelivery, :info)
    on_exit(fn -> Logger.delete_module_level(CloudScheduler.Scheduling.AlertDelivery) end)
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
