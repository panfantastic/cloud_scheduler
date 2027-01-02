defmodule CloudSchedulerWeb.Browser.SubscribeTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Accounts, FakeNotifier, Inventory, Scheduling, Tick}

  @moduletag :capture_log
  # High enough that nothing has to be scrolled into view.
  @sam [
    viewport: %{width: 1360, height: 1700},
    timezone_id: "Europe/London",
    extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
  ]
  @moduletag browser_context_opts: @sam

  setup do
    put_setting(:account_admin_emails, [])
    put_setting(:silence_tag_key, "scheduler_silent")
    account(specific_slack_channel: "ops")
    at("10:00")
    cloud_instance("i-1", state: :running, tags: %{"Name" => "db-1"})
    cloud_instance("i-off")
    cloud_instance("i-quiet", state: :running, tags: %{"scheduler_silent" => "yes"})
    Tick.start()
    {:ok, id: seen("i-1").id}
  end

  defp manage(conn, id \\ "i-1") do
    conn
    |> visit("/?manage=#{seen(id).id}")
    |> assert_has("[data-phx-main].phx-connected")
    |> assert_has("#manage #subscribe-box")
  end

  defp js(conn, script) do
    test = self()
    evaluate(conn, script, &send(test, {:js, &1}))
    assert_receive {:js, result}
    result
  end

  # Every row, title and control, but not what takes another's place.
  defp places(conn) do
    places =
      js(conn, """
      [...document.querySelectorAll("[data-instance], #manage button, #manage input, #manage section, #lock-title, #subscribe-title, #manage [role=checkbox]")]
        .filter(el => !el.closest("dialog, .help-box") && !["lock", "unlock", "subscribe", "unsubscribe"].includes(el.id))
        .map(el => el.getBoundingClientRect())
        .map(r => [r.x, r.y, r.height].map(Math.round))
      """)

    assert length(places) > 15
    places
  end

  # Everything that the controls can show or read out, also what is out of sight.
  defp no_slack(conn) do
    refute js(conn, "document.querySelector('#manage').outerHTML") =~ ~r/slack/i
    conn
  end

  defp subscribed?(id, email \\ "sam@example.com"),
    do: Inventory.get_subscription!(id, user(email).id) != nil

  test "S99 subscribing: one press each way, and nothing moves", %{conn: conn, id: id} do
    conn =
      conn
      |> manage()
      |> assert_has("#lock-title", text: "Not locked")
      |> assert_has("#lock-box", text: "Anyone can change it.")
      |> assert_has("#subscribe-title", text: "Not subscribed")
      |> assert_has("#subscribe-box", text: "You won't get a direct message before it stops.")
      |> assert_has("#unsubscribe-on-stop[disabled][aria-checked=true]")
      |> assert_has("#subscribe-box .hero-chat-bubble-left")
      |> no_slack()
      |> screenshot("s99_neither.png")

    before = places(conn)

    conn =
      conn
      |> click_button("Subscribe")
      |> assert_has("#subscribe-title", text: "Subscribed", exact: true)
      |> assert_has("#subscribe-box", text: "You'll get a direct message before it stops.")
      |> assert_has("#subscribe-box .bg-primary .hero-chat-bubble-left-solid")
      |> assert_has("#unsubscribe:focus")
      |> assert_has("#lock-title", text: "Not locked")
      |> no_slack()
      |> screenshot("s99_subscribed.png")

    assert places(conn) == before
    assert subscribed?(id)

    conn =
      conn
      |> click("#subscribe-box label")
      |> assert_has("#unsubscribe-on-stop[aria-checked=false]")

    assert places(conn) == before
    refute Inventory.get_subscription!(id, user("sam@example.com").id).end_on_stop

    conn =
      conn
      |> click_button("Unsubscribe")
      |> assert_has("#subscribe-title", text: "Not subscribed")
      |> assert_has("#subscribe:focus")
      |> assert_has("#unsubscribe-on-stop[disabled][aria-checked=true]")

    assert places(conn) == before
    refute subscribed?(id)
  end

  test "S99 subscribing: one's own lock includes the message, and leaves the subscription", ctx do
    conn = ctx.conn |> manage() |> click_button("Subscribe") |> assert_has("#unsubscribe")
    before = places(conn)

    conn =
      conn
      |> click_button("#lock", "Lock")
      |> assert_has("#lock-title", text: "Locked by you")
      |> assert_has("#subscribe-title", text: "Subscribed", exact: true)
      |> assert_has("#subscribe-box", text: "Your lock includes the direct message.")
      |> refute_has("#subscribe")
      |> refute_has("#unsubscribe")
      |> assert_has("#unsubscribe-on-stop[disabled]")
      |> no_slack()
      |> screenshot("s99_locked.png")

    assert places(conn) == before

    conn
    |> click_button("Unlock")
    |> assert_has("#lock-title", text: "Not locked")
    |> assert_has("#unsubscribe")
    |> assert_has("#unsubscribe-on-stop:not([disabled])")
  end

  test "S99 subscribing: works while someone else holds the lock", %{conn: conn, id: id} do
    Inventory.lock_instance!(id, actor: user("priya@example.com"))
    conn = conn |> manage() |> assert_has("#stop-now[disabled]")
    before = places(conn)

    conn =
      conn
      |> assert_has("#lock-title", text: "Locked by Priya")
      |> assert_has("#lock-box", text: "Only Priya or an admin can change it.")
      |> click_button("Subscribe")
      |> assert_has("#subscribe-title", text: "Subscribed", exact: true)
      |> no_slack()
      |> screenshot("s99_someone_elses.png")

    assert places(conn) == before
    assert seen("i-1").locked_by_id == user("priya@example.com").id

    # An admin reads that the lock doesn't keep them out.
    put_setting(:account_admin_emails, ["sam@example.com"])

    conn
    |> manage()
    |> assert_has("#lock-box", text: "You can still change it, because you are an admin.")
    |> no_slack()
  end

  test "S99 subscribing: nobody sees anyone else's", %{conn: conn, id: id} do
    Inventory.subscribe_to_instance!(id, actor: user("priya@example.com"))

    conn
    |> manage()
    |> assert_has("#subscribe-title", text: "Not subscribed")
    |> refute_has("#manage", text: "Priya")
  end

  test "S99 subscribing: also to an instance that is off", %{conn: conn} do
    conn
    |> manage("i-off")
    |> assert_has("#lock[disabled]")
    |> assert_has("#lock-box", text: "You can lock it once it is running.")
    |> click_button("Subscribe")
    |> assert_has("#unsubscribe")
    |> no_slack()

    assert subscribed?(seen("i-off").id)
  end

  test "S99 subscribing: ends on the page when the instance stops, if it is ticked", ctx do
    conn = ctx.conn |> manage() |> click_button("Subscribe") |> assert_has("#unsubscribe")
    Scheduling.stop_run!(ctx.id, actor: user("priya@example.com"))
    assert_has(conn, "#subscribe-title", text: "Not subscribed")
  end

  test "S99 no direct messages set up: the row says where to do that", %{conn: conn} do
    FakeNotifier.fail(:not_found, &(&1 == {:find, "sam@example.com"}))
    words = "Set up direct messages on your Account page first."

    conn = manage(conn)
    before = places(conn)

    # It is found out the first time.
    conn =
      conn
      |> click_button("Subscribe")
      |> assert_has("#subscribe-box", text: words)
      |> assert_has("#subscribe[disabled]")
      |> assert_has("#subscribe-title", text: "Not subscribed")
      |> refute_has("#sentence[role=alert]")
      |> no_slack()
      |> screenshot("s99_not_set_up.png")

    assert places(conn) == before

    # A lock promises no message then either.
    conn
    |> click_button("#lock", "Lock")
    |> assert_has("#lock-title", text: "Locked by you")
    |> assert_has("#subscribe-title", text: "Not subscribed")
    |> assert_has("#subscribe-box", text: words)
    |> click_link("Account page")
    |> assert_has("h1", text: "Account", exact: true)

    FakeNotifier.recover()
    conn |> visit("/me") |> assert_has("#slack-state", text: "Connected as Sam")

    conn
    |> manage()
    |> assert_has("#subscribe-box", text: "Your lock includes the direct message.")
  end

  test "S99 no message service at all: the button is off", %{conn: conn} do
    put_setting(:slack_bot_token, nil)

    conn
    |> manage()
    |> assert_has("#subscribe[disabled]")
    |> assert_has("#subscribe-box", text: "Set up direct messages on your Account page first.")
    |> no_slack()
  end

  @tag browser_context_opts: Keyword.delete(@sam, :extra_http_headers)
  test "S99 straight from an admin network there is nobody to tell", %{conn: conn, id: id} do
    put_setting(:api_local_addr_ranges, ["127.0.0.1/32"])
    put_setting(:trusted_proxies, [])

    conn =
      conn
      |> visit(
        "http://127.0.0.1:#{URI.parse(CloudSchedulerWeb.Endpoint.url()).port}/?manage=#{id}"
      )
      |> assert_has("#subscribe[disabled]")
      |> assert_has("#subscribe-box", text: "Only someone who is signed in can get direct")

    Inventory.lock_instance!(id, actor: user("priya@example.com"))
    assert_has(conn, "#lock-box", text: "You can still change it, because you are an admin.")
  end

  test "S99 a direct message that failed: only its own reader sees that", %{conn: conn, id: id} do
    for who <- ["sam@example.com", "priya@example.com"],
        do: Inventory.subscribe_to_instance!(id, actor: user(who))

    FakeNotifier.fail("Slack: cannot_dm", &match?({:user, _}, &1))
    Scheduling.set_stop_time!(id, %{stop_at: utc("10:05")}, actor: user("lee@example.com"))
    Tick.run()

    conn
    |> manage()
    |> assert_has("#notice",
      text: "No direct message to you about this stop: cannot_dm. Check your Account page."
    )
    |> refute_has("#notice", text: "priya")
    |> no_slack()
    |> screenshot("s99_not_told.png")

    # Whoever holds the lock is named to everyone.
    Inventory.lock_instance!(id, actor: user("priya@example.com"))
    Tick.run()

    conn
    |> manage()
    |> assert_has("#notice", text: "No direct message to priya@example.com about this stop:")
    |> assert_has("#notice", text: "No direct message to you about this stop:")
  end

  test "S99 channels: what goes wrong with them names no service either", %{conn: conn, id: id} do
    FakeNotifier.fail("Slack: channel_not_found", &match?({:channel, _}, &1))
    Scheduling.set_stop_time!(id, %{stop_at: utc("10:05")}, actor: user("lee@example.com"))
    Tick.run()

    conn
    |> manage()
    |> assert_has("#notice",
      text: "No channel alert for this stop: channel_not_found (ops). Contact support."
    )
    |> no_slack()

    conn
    |> manage("i-quiet")
    |> assert_has("#silenced", text: "Channel alerts are silenced by its tag scheduler_silent.")
    |> assert_has("#manage [data-role=silenced][title='Channel alerts are silenced by its tag']")
    |> no_slack()
  end

  test "S99 help: what subscribing does", %{conn: conn} do
    conn
    |> manage()
    |> click("#help-subscribe [data-help]")
    |> assert_has("#help-subscribe-box[data-at='1']", text: "Subscribe to an instance")
    |> assert_has("#help-subscribe-box", text: "It doesn't stop other people changing it.")
    |> assert_has("#help-subscribe-box[data-at='2']", timeout: 5000)
    |> screenshot("s99_help.png")
  end

  for width <- [320, 390, 800, 1100, 1360] do
    @tag browser_context_opts: Keyword.put(@sam, :viewport, %{width: width, height: 1000})
    test "S99 both rows have room for every message, #{width} wide", %{conn: conn, id: id} do
      room = """
      ['#lock-box', '#subscribe-box'].map(id => document.querySelector(id))
        .map(box => box.scrollHeight - box.clientHeight)
        .concat(document.documentElement.scrollWidth - innerWidth)
      """

      # Any words are beside the tick and the help, not under them.
      fits = fn conn ->
        assert [0, 0, sideways] = js(conn, room)
        assert sideways <= 0
        conn
      end

      conn =
        conn
        |> visit("/instances/#{id}")
        |> assert_has("[data-phx-main].phx-connected")
        |> screenshot("s99_width_#{unquote(width)}.png")
        |> fits.()
        |> click_button("Subscribe")
        |> assert_has("#unsubscribe")
        |> fits.()
        |> screenshot("s99_width_#{unquote(width)}.png")
        |> click_button("#lock", "Lock")
        |> assert_has("#lock-title", text: "by you")
        |> fits.()

      Inventory.unlock_instance!(id, actor: user("sam@example.com"))
      Inventory.lock_instance!(id, actor: user("bartholomew.featherstone@example.com"))

      conn =
        conn |> assert_has("#lock-title", text: "Bartholomew Featherstone") |> fits.()

      Accounts.set_slack!(Accounts.get_user!("sam@example.com"), %{
        slack_contact: nil,
        slack_user_id: nil,
        slack_checked_at: utc("10:00")
      })

      conn
      |> visit("/instances/#{id}")
      |> assert_has("#subscribe-box", text: "Set up direct messages")
      |> fits.()
    end
  end
end
