defmodule CloudScheduler.Scheduling.ChannelsTest do
  @moduledoc "Which channels are told about a stop. SPEC.md, section 6."
  use CloudScheduler.DataCase

  alias CloudScheduler.{AlertChannels, Configuration, Inventory, Scheduling, Settings, Tick}
  alias CloudScheduler.Inventory.Poller
  alias CloudScheduler.Scheduling.Warnings

  @moduletag :capture_log

  setup do
    for name <- Configuration.names(),
        do: put_setting(name, Application.fetch_env!(:cloud_scheduler, name))

    put_setting(:account_admin_emails, ["sam@example.com"])
    at("09:00")
    {:ok, user: user()}
  end

  defp default(user, channel),
    do: :ok = Configuration.change(%{default_slack_channel: channel}, user)

  defp channel_tag(user, key),
    do: :ok = Configuration.change(%{channel_tag_key: key}, user)

  # An instance that stops at 10:00, which is told about from 09:45.
  defp stops_soon(user, tags \\ %{}) do
    cloud_instance("i-1", tags: Map.merge(%{"Name" => "web-1"}, tags))
    Poller.poll_all()
    Scheduling.start_run!(seen("i-1").id, %{minutes: 60}, actor: user)
  end

  defp told do
    Enum.sort(
      for %{at: at, target: target} <- FakeNotifier.messages(),
          do: {Calendar.strftime(at, "%H:%M"), elem(target, 1)}
    )
  end

  for {specific, override, tag, told} <- [
        {nil, false, nil, ["ops"]},
        {"prod", false, nil, ["ops", "prod"]},
        {"prod", true, nil, ["prod"]},
        {nil, true, nil, []},
        # The instance's own channel is in the place of the account's.
        {"prod", false, "web", ["ops", "web"]},
        {"prod", true, "web", ["web"]},
        {nil, false, "web", ["ops", "web"]},
        {nil, true, "web", ["web"]},
        # The same one twice.
        {"ops", false, nil, ["ops"]},
        {"prod", false, "#ops", ["ops"]},
        {"prod", false, " # ", ["ops", "prod"]}
      ] do
    test "S92 the channels: specific #{inspect(specific)}, override #{override}, tag #{inspect(tag)}",
         %{user: user} do
      default(user, "ops")

      channel_tag(user, "slack")

      account(
        specific_slack_channel: unquote(specific),
        override_default_channel: unquote(override)
      )

      tags = if unquote(tag), do: %{"slack" => unquote(tag)}, else: %{}
      stops_soon(user, tags)
      tick_until("09:59")
      assert told() == for(name <- unquote(told), do: {"09:45", name})
      run = open_run("i-1")

      if unquote(told) == [],
        do: assert(run.warn_error =~ "no Slack channel"),
        else: assert(%{warn_error: nil, warned_at: %DateTime{}} = run)
    end
  end

  test "S97 the tag for a channel: one key counts for every account", %{user: user} do
    default(user, "ops")
    channel_tag(user, " slack ")
    assert Settings.channel_tag_key() == "slack"
    account(specific_slack_channel: "prod")
    account(name: "Second", account_ref: "222222222222", specific_slack_channel: "dev")
    tags = &%{"Name" => &1, "slack" => &2}
    cloud_instance("i-1", tags: tags.("web-1", "web"))
    cloud_instance("i-2", tags: tags.("web-2", "web2"), account_ref: "222222222222")
    Poller.poll_all()
    for id <- ["i-1", "i-2"], do: Scheduling.start_run!(seen(id).id, %{minutes: 60}, actor: user)
    tick_until("09:50")
    assert Enum.sort(for {_, name} <- told(), do: name) == ["ops", "ops", "web", "web2"]
  end

  test "S97 the tag for a channel: after a change of the key only the new one counts",
       %{user: user} do
    default(user, "ops")
    channel_tag(user, "slack")
    channel_tag(user, "other")
    account()
    stops_soon(user, %{"slack" => "web", "other" => "team"})
    tick_until("09:50")
    assert told() == [{"09:45", "ops"}, {"09:45", "team"}]
  end

  test "S97 the tag for a channel: only an admin chooses none, and not over someone's choice",
       %{user: user} do
    tags_differed()
    other = user("lee@example.com")
    assert {:error, :forbidden} = Configuration.use_no_channel_tag(other)
    assert {:error, :forbidden} = Configuration.use_no_channel_tag(nil)
    assert Configuration.mixed_channel_tags() =~ "slack (Main)"

    channel_tag(user, "slack")
    Configuration.use_no_channel_tag(user)
    :ok = Configuration.load()
    assert Settings.channel_tag_key() == "slack"
  end

  test "S97 the tag for a channel: without a key it means nothing",
       %{user: user} do
    default(user, "ops")
    channel_tag(user, "slack")
    channel_tag(user, "")
    assert Settings.channel_tag_key() == nil
    account(specific_slack_channel: "prod")
    stops_soon(user, %{"slack" => "web"})
    tick_until("09:50")
    assert told() == [{"09:45", "ops"}, {"09:45", "prod"}]
  end

  test "S97 the tag for a channel: a key that AWS doesn't allow is refused", %{user: user} do
    long = String.duplicate("x", 129)
    assert {:error, errors} = Configuration.change(%{channel_tag_key: long}, user)
    assert errors[:channel_tag_key] =~ "Type the key of one tag"
  end

  describe "S96 a silent instance:" do
    setup ctx do
      default(ctx.user, "ops")
      channel_tag(ctx.user, "slack")
      account(specific_slack_channel: "prod")
      :ok = Configuration.change(%{silence_tag_key: " scheduler_silent "}, ctx.user)
    end

    for {value, silent?} <- [
          {"true", true},
          {"Yes", true},
          {"false", false},
          {"", false},
          {"maybe", false},
          {nil, false}
        ] do
      test "its tag is #{inspect(value)}", %{user: user} do
        tags = if unquote(value), do: %{"scheduler_silent" => unquote(value)}, else: %{}
        stops_soon(user, Map.put(tags, "slack", "web"))
        tick_until("10:05")
        assert told() == if(unquote(silent?), do: [], else: [{"09:45", "ops"}, {"09:45", "web"}])
      end
    end

    test "whoever has locked it still gets their message", %{user: user} do
      stops_soon(user, %{"scheduler_silent" => "true"})
      tick_until("09:10")
      Inventory.lock_instance!(seen("i-1").id, actor: user)
      tick_until("09:59")
      assert told() == [{"09:45", "sam@example.com"}]
    end

    test "nothing in the channels about a late stop, and its holder is told", %{user: user} do
      stops_soon(user, %{"scheduler_silent" => "true"})
      tick_until("09:10")
      Inventory.lock_instance!(seen("i-1").id, actor: user)
      at("10:30")
      tick_until("10:35")
      assert [{_, "sam@example.com"}] = told()
    end

    test "the tag goes on or off while an alert is still to be sent", %{user: user} do
      stops_soon(user)
      FakeNotifier.fail("down")
      tick_until("09:46")
      FakeNotifier.recover()
      retag(%{"Name" => "web-1", "scheduler_silent" => "true"})
      tick_until("09:50")
      assert told() == []
      retag(%{"Name" => "web-1"})
      tick_until("09:51")
      assert told() == [{"09:51", "ops"}, {"09:51", "prod"}]
    end

    test "without the setting, or with another key, the tag means nothing", %{user: user} do
      :ok = Configuration.change(%{silence_tag_key: ""}, user)
      assert Settings.silence_tag_key() == nil
      stops_soon(user, %{"scheduler_silent" => "true"})
      tick_until("09:50")
      assert length(told()) == 2
    end

    test "a key that AWS doesn't allow is refused", %{user: user} do
      long = String.duplicate("x", 129)
      assert {:error, errors} = Configuration.change(%{silence_tag_key: long}, user)
      assert errors[:silence_tag_key] =~ "Type the key of one tag"
    end

    defp retag(tags) do
      cloud_instance("i-1", tags: tags, state: :running)
      Poller.poll_all()
    end
  end

  test "S92 the channels: one that fails is tried again alone", %{user: user} do
    default(user, "ops")
    account(specific_slack_channel: "prod")
    stops_soon(user)
    FakeNotifier.fail("Slack: channel_not_found", &(&1 == {:channel, "prod"}))
    tick_until("09:47")
    assert told() == [{"09:45", "ops"}]

    assert %{warned_at: nil, told_channels: ["ops"], warn_error: error} = open_run("i-1")
    assert error == "Slack: channel_not_found (prod)"

    FakeNotifier.recover()
    tick_until("09:59")
    assert told() == [{"09:45", "ops"}, {"09:48", "prod"}]
    assert %{warn_error: nil, warned_at: %DateTime{}} = open_run("i-1")
  end

  test "S92 the channels: both fail, for one reason or for two", %{user: user} do
    default(user, "ops")
    account(specific_slack_channel: "prod")
    stops_soon(user)
    FakeNotifier.fail("Slack: invalid_auth")
    tick_until("09:45")
    assert open_run("i-1").warn_error == "Slack: invalid_auth (ops, prod)"

    put_setting(:notifier, __MODULE__.EachItsOwn)
    tick_until("09:46")
    assert open_run("i-1").warn_error == "Slack: no to ops (ops), and Slack: no to prod (prod)"
  end

  defmodule EachItsOwn do
    def notify({:channel, name}, _message), do: {:error, "Slack: no to #{name}"}
  end

  test "S92 the channels: one fails once while Slack makes the other wait", %{user: user} do
    put_setting(:alert_ms, %{turn: 1, save_again: 1, gather: 0, look_again: 50})
    default(user, "ops")
    account(specific_slack_channel: "prod")
    stops_soon(user)
    tick_until("09:44")
    {:ok, _} = start_supervised({Agent, fn -> MapSet.new() end} |> named(:tried))
    put_setting(:notifier, __MODULE__.OneWaits)
    at("09:45")
    [pid] = Warnings.start(FakeClock.now())
    Process.sleep(400)
    # It was tried again meanwhile, and saved.
    assert told() == [{"09:45", "prod"}]
    assert %{told_channels: ["prod"], warned_at: nil, warn_error: error} = open_run("i-1")
    assert error == "ratelimited (ops)"
    assert Process.alive?(pid)
    Task.Supervisor.terminate_child(CloudScheduler.TaskSupervisor, pid)
  end

  defp named({Agent, fun}, name),
    do: %{id: name, start: {Agent, :start_link, [fun, [name: name]]}}

  defmodule OneWaits do
    def notify({:channel, "ops"}, _message), do: {:busy, 60_000, "ratelimited"}

    def notify(target, message) do
      if Agent.get_and_update(:tried, &{target in &1, MapSet.put(&1, target)}),
        do: CloudScheduler.FakeNotifier.notify(target, message),
        else: {:error, "HTTP status 503"}
    end
  end

  test "S92 the channels: taking away the one that fails ends it", %{user: user} do
    default(user, "ops")
    account = account(specific_slack_channel: "prod")
    stops_soon(user)
    FakeNotifier.fail("Slack: channel_not_found", &(&1 == {:channel, "prod"}))
    tick_until("09:47")
    Inventory.update_account!(account, %{specific_slack_channel: ""})
    tick_until("09:48")
    assert %{warn_error: nil, warned_at: %DateTime{}} = open_run("i-1")
    assert told() == [{"09:45", "ops"}]
  end

  test "S92 the channels: a stop that is moved is told to both again", %{user: user} do
    default(user, "ops")
    account(specific_slack_channel: "prod")
    stops_soon(user)
    FakeNotifier.fail("Slack: channel_not_found", &(&1 == {:channel, "prod"}))
    tick_until("09:46")
    FakeNotifier.recover()
    Scheduling.extend_run!(seen("i-1").id, 60, actor: user)
    assert open_run("i-1").told_channels == []
    tick_until("10:50")
    assert told() == [{"09:45", "ops"}, {"10:45", "ops"}, {"10:45", "prod"}]
  end

  test "S92 the channels: a late stop is told to both", %{user: user} do
    default(user, "ops")
    account(specific_slack_channel: "prod")
    Tick.start()
    stops_soon(user)
    tick_until("09:50")
    at("10:30")
    Tick.start()
    Tick.run()
    tick_until("10:33")
    assert [{"09:45", _}, {"09:45", _}, {"10:30", "ops"}, {"10:30", "prod"}] = told()
  end

  test "S92 the channels: the holder's own time is shorter, and they move a near stop twice",
       %{user: user} do
    default(user, "ops")
    account(specific_slack_channel: "prod")
    CloudScheduler.Accounts.set_warn_minutes!(user, 5)
    stops_soon(user)
    id = seen("i-1").id
    Inventory.lock_instance!(id, actor: user)
    tick_until("09:10")
    Scheduling.set_stop_time!(id, %{stop_at: utc("09:22")}, actor: user)
    tick_until("09:12")
    Scheduling.set_stop_time!(id, %{stop_at: utc("09:20")}, actor: user)
    tick_until("09:19")

    assert told() == [
             {"09:11", "ops"},
             {"09:11", "prod"},
             {"09:13", "ops"},
             {"09:13", "prod"},
             {"09:15", "sam@example.com"}
           ]
  end

  test "S92 the channels: the tag's and the account's both fail, and the default has it",
       %{user: user} do
    default(user, "ops")
    channel_tag(user, "slack")
    account(specific_slack_channel: "prod")
    stops_soon(user, %{"slack" => "web"})
    FakeNotifier.fail("no", &(&1 != {:channel, "ops"}))
    tick_until("09:45")
    assert told() == [{"09:45", "ops"}]
    tried = for %{target: {_, name}} <- FakeNotifier.attempts(), do: name
    assert Enum.sort(tried) == ["ops", "prod", "web"]
    assert open_run("i-1").warn_error == "no (web, prod)"
  end

  test "S92 the channels: the tag names the default one, which fails", %{user: user} do
    default(user, "ops")
    channel_tag(user, "slack")
    account(specific_slack_channel: "prod")
    stops_soon(user, %{"slack" => "#ops"})
    FakeNotifier.fail("no", &(&1 == {:channel, "ops"}))
    tick_until("09:59")
    assert told() == [{"09:45", "prod"}]
  end

  test "S92 the channels: no channel is left after one was told", %{user: user} do
    default(user, "ops")
    account = account(specific_slack_channel: "prod")
    stops_soon(user)
    FakeNotifier.fail("no", &(&1 == {:channel, "prod"}))
    tick_until("09:46")
    changes = %{specific_slack_channel: nil, override_default_channel: true}
    Inventory.update_account!(account, changes)
    tick_until("09:47")
    assert %{warn_error: nil, warned_at: %DateTime{}} = open_run("i-1")
  end

  test "S92 the channels: the default can be set while other settings don't go together",
       %{user: user} do
    # As the environment can have them.
    put_setting(:warn_minutes, 10)
    default(user, "ops")
    assert Settings.default_slack_channel() == "ops"
  end

  test "S92 the channels: a \"#\" in front is left out, and an ID stays as it is",
       %{user: user} do
    default(user, " #ops ")
    assert Settings.default_slack_channel() == "ops"

    account = account(specific_slack_channel: "#prod")
    assert account.specific_slack_channel == "prod"
    assert account.override_default_channel == false

    for {typed, kept} <- [{"C0123ABCD", "C0123ABCD"}, {"#", nil}, {"  ", nil}, {nil, nil}] do
      updated = Inventory.update_account!(account, %{specific_slack_channel: typed})
      assert {typed, updated.specific_slack_channel} == {typed, kept}
    end
  end

  test "S92 the channels: more than one in a field is refused", %{user: user} do
    account = account()

    for typed <- ["ops, prod", "ops prod", "#ops,#prod", String.duplicate("x", 201)] do
      assert {:error, %{default_slack_channel: error}} =
               Configuration.change(%{default_slack_channel: typed}, user)

      assert error == "Type the name or ID of one channel, such as ops."
      assert {:error, _} = Inventory.update_account(account, %{specific_slack_channel: typed})
    end

    assert Settings.default_slack_channel() == nil
  end

  test "S92 the channels: the default is kept, also after a restart, and can be taken away",
       %{user: user} do
    default(user, "#ops")
    Application.put_env(:cloud_scheduler, :default_slack_channel, nil)
    :ok = Configuration.load()
    assert Settings.default_slack_channel() == "ops"

    default(user, "")
    assert Settings.default_slack_channel() == nil
    :ok = Configuration.load()
    assert Settings.default_slack_channel() == nil

    assert [%{old_value: "ops", value: ""}, %{old_value: "", value: "ops"}] =
             Configuration.history()
  end

  test "S92 the channels: what the page says about an account" do
    for {specific, override, default, routes, fix} <- [
          {nil, false, "ops", [{"ops", "Default channel"}], nil},
          {"prod", false, "ops", [{"ops", "Default channel"}, {"prod", "Specific channel"}], nil},
          {"prod", true, "ops", [{"prod", "Specific channel"}], nil},
          {"#ops", false, "ops", [{"ops", "Default and specific"}], nil},
          {"", true, "ops", [], "Add a specific channel, or turn Override off."},
          {nil, false, nil, [], "Add a specific channel, or a default channel in Settings."},
          # Turning Override off would change nothing.
          {nil, true, nil, [], "Add a specific channel."}
        ] do
      assert AlertChannels.routes(specific, override, default) == routes
      if fix, do: assert(AlertChannels.fix(override, default) == fix)
    end
  end
end
