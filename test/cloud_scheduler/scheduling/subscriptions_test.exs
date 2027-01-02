defmodule CloudScheduler.Scheduling.SubscriptionsTest do
  @moduledoc "S99: who is subscribed to an instance, and the direct messages that brings."
  use CloudScheduler.DataCase

  alias CloudScheduler.{Accounts, Inventory, Scheduling, Tick}
  alias CloudScheduler.Accounts.DirectAdmin
  alias CloudScheduler.Inventory.AccountSwitch

  @moduletag :capture_log
  @channel {:channel, "ops"}
  @sam {:user, "sam@example.com"}
  @priya {:user, "priya@example.com"}

  setup do
    account(specific_slack_channel: "ops")
    at("08:58")
    cloud_instance("i-1", tags: %{"Name" => "db-1"})
    Tick.start()
    {:ok, id: seen("i-1").id, sam: user("sam@example.com"), priya: user("priya@example.com")}
  end

  # It stops at 09:58, and everyone is due to be told at 09:43.
  defp run_for(minutes \\ 60),
    do: Scheduling.start_run!(seen("i-1").id, %{minutes: minutes}, actor: user("lee@example.com"))

  defp subscribe(id, who), do: Inventory.subscribe_to_instance!(id, actor: who)
  defp keep(id, who), do: Inventory.set_unsubscribe_on_stop!(id, false, actor: who)
  defp subscribed?(id, who), do: Inventory.get_subscription!(id, who.id) != nil

  defp silence do
    put_setting(:silence_tag_key, "quiet")
    FakeProvider.change_instance("i-1", tags: %{"InstanceScheduler" => "yes", "quiet" => "yes"})
    Inventory.Poller.poll_all()
  end

  defp next_look, do: Scheduling.Warnings.next(FakeClock.now())

  defp told do
    for(
      %{at: at, target: to} <- FakeNotifier.messages(),
      do: {Calendar.strftime(at, "%H:%M"), to}
    )
    |> Enum.sort()
  end

  defp told(whom), do: for({at, ^whom} <- told(), do: at)

  defp last_to(whom) do
    FakeNotifier.messages()
    |> Enum.filter(&(&1.target == whom))
    |> List.last()
    |> Map.get(:message)
  end

  describe "S99 who gets a direct message" do
    test "every subscriber, each at their own time, and nobody for starting or changing it",
         ctx do
      run_for()
      for who <- [ctx.sam, ctx.priya], do: subscribe(ctx.id, who)
      Accounts.set_warn_minutes!(ctx.priya, 30)
      Scheduling.extend_run!(ctx.id, 60, actor: user("lee@example.com"))
      tick_until("11:05")
      assert told() == [{"10:28", @priya}, {"10:43", @channel}, {"10:43", @sam}]
    end

    test "someone who holds the lock as well gets one, and afterwards has what they had", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      keep(ctx.id, ctx.sam)
      Inventory.lock_instance!(ctx.id, actor: ctx.sam)
      tick_until("09:50")
      assert told(@sam) == ["09:43"]
      assert last_to(@sam).text == "You locked it. Only you or an admin can add time."

      Inventory.unlock_instance!(ctx.id, actor: ctx.sam)
      assert %{end_on_stop: false} = Inventory.get_subscription!(ctx.id, ctx.sam.id)
      # It is the same stop, so they know.
      tick_until("09:57")
      assert told(@sam) == ["09:43"]
    end

    for silent? <- [true, false] do
      test "again when they subscribe afresh, also about the same stop (silenced: #{silent?})",
           ctx do
        if unquote(silent?), do: silence()
        run_for()
        Inventory.lock_instance!(ctx.id, actor: ctx.sam)
        tick_until("09:45")
        Inventory.unlock_instance!(ctx.id, actor: ctx.sam)
        tick_until("09:47")
        assert told(@sam) == ["09:43"]

        subscribe(ctx.id, ctx.sam)
        # They are told of it at once, and the channel isn't told again.
        assert next_look() == DateTime.add(utc("09:47"), 1)
        tick_until("09:50")
        assert told(@sam) == ["09:43", "09:48"]
        assert last_to(@sam).text == "You're subscribed."

        Inventory.unsubscribe_from_instance!(ctx.id, actor: ctx.sam)
        subscribe(ctx.id, ctx.sam)
        tick_until("10:05")
        assert told(@sam) == ["09:43", "09:48", "09:51"]
        assert told(@channel) == if(unquote(silent?), do: [], else: ["09:43"])
      end
    end

    test "once for each time they subscribe, so a second press brings nothing", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      subscribe(ctx.id, ctx.priya)
      tick_until("09:45")
      subscribe(ctx.id, ctx.sam)
      tick_until("10:05")
      assert told(@sam) == ["09:43"]
      assert told(@priya) == ["09:43"]
    end

    test "not again when they subscribe while they hold the lock", ctx do
      run_for()
      Inventory.lock_instance!(ctx.id, actor: ctx.sam)
      tick_until("09:45")
      subscribe(ctx.id, ctx.sam)
      tick_until("10:05")
      assert told(@sam) == ["09:43"]
    end

    test "nobody who has unsubscribed", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      tick_until("09:30")
      Inventory.unsubscribe_from_instance!(ctx.id, actor: ctx.sam)
      tick_until("10:05")
      assert told() == [{"09:43", @channel}]
    end

    test "when a tag silences the channels too", ctx do
      silence()
      run_for()
      subscribe(ctx.id, ctx.sam)
      tick_until("10:05")
      assert told() == [{"09:43", @sam}]
    end

    test "again when the stop is moved", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      tick_until("09:45")
      Scheduling.extend_run!(ctx.id, 60, actor: ctx.priya)
      tick_until("11:05")
      assert told(@sam) == ["09:43", "10:43"]
    end

    test "at once, if it stops sooner than their own time", ctx do
      run_for()
      tick_until("09:55")
      subscribe(ctx.id, ctx.sam)
      tick_until("09:56")
      assert told(@sam) == ["09:56"]
    end

    test "not for Stop now", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      tick_until("09:10")
      Scheduling.stop_run!(ctx.id, actor: ctx.priya)
      tick_until("09:58")
      assert told() == []
    end

    test "that it has stopped, if they couldn't be told in time", ctx do
      run_for()
      for who <- [ctx.sam, ctx.priya], do: subscribe(ctx.id, who)
      FakeNotifier.fail("down", &(&1 == @sam))
      tick_until("10:05")
      # The subscription ended with the stop, and they are still to be told.
      refute subscribed?(ctx.id, ctx.sam)
      assert dm_error("i-1") == "down"
      FakeNotifier.recover()
      tick_until("10:30")
      assert dm_error("i-1") == nil
      assert told(@sam) == ["10:06"]
      assert told(@priya) == ["09:43"]
      assert last_to(@sam).title =~ "db-1 was due to stop at 09:58"
      assert last_to(@sam).title =~ "has now stopped"
    end

    test "that it has stopped, also if they subscribed again meanwhile", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      FakeNotifier.fail("down", &(&1 == @sam))
      tick_until("10:05")
      subscribe(ctx.id, ctx.sam)
      FakeNotifier.recover()
      tick_until("10:30")
      assert told(@sam) == ["10:06"]
      assert subscribed?(ctx.id, ctx.sam)
    end

    test "nobody who unsubscribed before that", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      keep(ctx.id, ctx.sam)
      FakeNotifier.fail("down", &(&1 == @sam))
      tick_until("10:05")
      Inventory.unsubscribe_from_instance!(ctx.id, actor: ctx.sam)
      FakeNotifier.recover()
      tick_until("10:30")
      assert told(@sam) == []
    end

    test "that the stop was late, when the app was off", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      tick_until("09:45")
      at("10:20")
      Tick.run()
      Tick.run()
      assert told(@sam) == ["09:43", "10:20"]
    end
  end

  describe "S99 what the message says" do
    test "to a subscriber", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      tick_until("09:45")
      assert %{text: "You're subscribed.", link: {"Add time to db-1", url}} = last_to(@sam)
      assert last_to(@sam).title =~ "db-1 stops at 09:58 today"
      assert url =~ "/instances/#{ctx.id}"
    end

    test "to a subscriber while someone else holds the lock", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      Inventory.lock_instance!(ctx.id, actor: ctx.priya)
      tick_until("09:45")

      assert %{
               text: "Locked by Priya. Only Priya or an admin can add time.",
               link: {"Open db-1", _}
             } = last_to(@sam)

      assert last_to(@priya).text =~ "You locked it."
    end
  end

  describe "S99 when a subscription ends" do
    for how <- ["someone", "the app", "AWS"] do
      test "ticked: with the stop, also when #{how} stops it", ctx do
        run_for()
        Tick.run()
        subscribe(ctx.id, ctx.sam)
        subscribe(ctx.id, ctx.priya)
        keep(ctx.id, ctx.priya)

        case unquote(how) do
          "someone" ->
            Scheduling.stop_run!(ctx.id, actor: ctx.priya)

          "the app" ->
            tick_until("09:58")

          "AWS" ->
            tick_until("09:10")
            FakeProvider.change_instance("i-1", state: :stopped)
        end

        tick_until("10:05")
        assert seen("i-1").observed_state == :stopped
        refute subscribed?(ctx.id, ctx.sam)
        assert subscribed?(ctx.id, ctx.priya)
      end
    end

    test "not ticked: it counts for the next stop too", ctx do
      run_for()
      subscribe(ctx.id, ctx.sam)
      keep(ctx.id, ctx.sam)
      tick_until("10:05")
      run_for()
      tick_until("11:30")
      assert told(@sam) == ["09:43", "10:50"]
    end

    test "subscribed while it is off: with the next stop, after a message", ctx do
      subscribe(ctx.id, ctx.sam)
      Tick.run()
      assert subscribed?(ctx.id, ctx.sam)
      run_for()
      tick_until("10:05")
      assert told(@sam) == ["09:43"]
      refute subscribed?(ctx.id, ctx.sam)
    end

    test "not with a start that fails, or that was a dry run", ctx do
      subscribe(ctx.id, ctx.sam)
      FakeProvider.fail([call: :start], "UnauthorizedOperation")
      run_for()
      tick_until("09:30")
      assert seen("i-1").power_error != nil
      assert subscribed?(ctx.id, ctx.sam)

      FakeProvider.recover()
      put_setting(:power_actions, :dry_run)
      run_for()
      assert subscribed?(ctx.id, ctx.sam)
    end

    test "not with a start that was never sent", ctx do
      subscribe(ctx.id, ctx.sam)
      # AWS can't be read, so the start waits.
      FakeProvider.fail([call: :get_instance], "RequestLimitExceeded")
      run_for()
      assert open_run("i-1").status == :starting
      assert sent(:start) == []
      Scheduling.stop_run!(ctx.id, actor: ctx.priya)
      assert open_run("i-1") == nil
      assert subscribed?(ctx.id, ctx.sam)
    end

    test "not when the account is switched off, unless it stops meanwhile", ctx do
      run_for()
      Tick.run()
      subscribe(ctx.id, ctx.sam)
      account = Ash.load!(seen("i-1"), :account).account
      account = AccountSwitch.off(account)
      assert open_run("i-1") == nil
      assert subscribed?(ctx.id, ctx.sam)

      FakeProvider.change_instance("i-1", state: :stopped)
      AccountSwitch.on(account)
      tick_until("09:10")
      Inventory.Poller.poll_all()
      assert seen("i-1").observed_state == :stopped
      refute subscribed?(ctx.id, ctx.sam)
    end

    test "when the app can do nothing with the instance any more", ctx do
      subscribe(ctx.id, ctx.sam)
      keep(ctx.id, ctx.sam)
      FakeProvider.change_instance("i-1", tags: %{"Name" => "db-1", "InstanceScheduler" => "no"})
      Inventory.Poller.poll_all()
      refute subscribed?(ctx.id, ctx.sam)
    end
  end

  describe "S99 who can subscribe" do
    test "someone else's lock keeps nobody out, and isn't changed", ctx do
      run_for()
      Inventory.lock_instance!(ctx.id, actor: ctx.priya)
      subscribe(ctx.id, ctx.sam)
      keep(ctx.id, ctx.sam)
      Inventory.unsubscribe_from_instance!(ctx.id, actor: ctx.sam)
      assert seen("i-1").locked_by_id == ctx.priya.id
    end

    test "a second press leaves the tick as it is", ctx do
      subscribe(ctx.id, ctx.sam)
      keep(ctx.id, ctx.sam)
      subscribe(ctx.id, ctx.sam)
      assert %{end_on_stop: false} = Inventory.get_subscription!(ctx.id, ctx.sam.id)
      # And each time afresh it is ticked.
      Inventory.unsubscribe_from_instance!(ctx.id, actor: ctx.sam)
      Inventory.unsubscribe_from_instance!(ctx.id, actor: ctx.sam)
      subscribe(ctx.id, ctx.sam)
      assert %{end_on_stop: true} = Inventory.get_subscription!(ctx.id, ctx.sam.id)
    end

    test "nobody from an admin network, because there is no one to tell", ctx do
      admin = user(DirectAdmin.email("127.0.0.1"))

      assert {:error, error} = Inventory.subscribe_to_instance(ctx.id, actor: admin)
      assert Exception.message(error) =~ "Only someone who is signed in can get direct messages."
      assert {:error, _error} = Inventory.subscribe_to_instance(ctx.id)
    end

    test "not someone who can't be found, and the page remembers that", ctx do
      FakeNotifier.fail(:not_found, &(&1 == {:find, "sam@example.com"}))
      assert {:error, error} = Inventory.subscribe_to_instance(ctx.id, actor: ctx.sam)
      message = Exception.message(error)
      assert message =~ "Set up direct messages on your Account page first."
      refute message =~ ~r/slack/i
      refute subscribed?(ctx.id, ctx.sam)

      assert {:error, :set_up} =
               Scheduling.Subscriptions.reachable(Accounts.get_user!("sam@example.com"))
    end

    test "someone for whom the answer didn't come, because it can still arrive", ctx do
      FakeNotifier.fail("down", &(&1 == {:find, "sam@example.com"}))
      subscribe(ctx.id, ctx.sam)
      assert subscribed?(ctx.id, ctx.sam)
    end

    test "the tick of someone who isn't subscribed", ctx do
      assert {:error, error} = Inventory.set_unsubscribe_on_stop(ctx.id, false, actor: ctx.sam)
      assert Exception.message(error) =~ "You aren't subscribed"
    end
  end
end
