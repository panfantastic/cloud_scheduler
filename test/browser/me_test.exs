defmodule CloudSchedulerWeb.Browser.MeTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Accounts, FakeNotifier}

  @moduletag :capture_log
  @moduletag browser_context_opts: [
               timezone_id: "Europe/London",
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  @field "Slack email or member ID"

  defp open(conn) do
    conn
    |> visit("/")
    |> click_link("header a[href='/me']", "Account")
    |> assert_has("h1", text: "Account", exact: true)
    |> assert_has("[data-phx-main].phx-connected")
  end

  defp sam, do: Accounts.get_user!("sam@example.com")
  defp contact, do: sam().slack_contact
  defp unknown(who), do: FakeNotifier.fail(:not_found, &(&1 == {:find, who}))

  test "S63 own Slack details: someone whom Slack knows by their email has nothing to do", ctx do
    conn =
      ctx.conn
      |> open()
      |> assert_has("#slack-state", text: "Connected as Sam")
      |> assert_has("#contact[value='sam@example.com']")
      |> assert_has("#connect:enabled:not(.btn-primary)", text: "Send a test message")
      |> screenshot("s63_connected.png")

    assert FakeNotifier.messages() == []

    conn
    |> click_button("Send a test message")
    |> assert_has("#result", text: "Test sent. Look for it in Slack.")

    assert [%{target: {:user, "sam@example.com"}, message: "This is a test" <> _}] =
             FakeNotifier.messages()

    assert contact() == nil
  end

  test "S63 own Slack details: one press looks them up, saves and sends a test", %{conn: conn} do
    unknown("sam@example.com")

    conn
    |> open()
    |> assert_has("#slack-state", text: "Not connected")
    |> assert_has("#connect.btn-primary:enabled", text: "Connect and send a test")
    |> screenshot("s63_not_connected.png")
    |> fill_in(@field, with: "sammy@example.org")
    |> click_button("Connect and send a test")
    |> assert_has("#slack-state", text: "Connected as Sammy")
    |> assert_has("#result", text: "Test sent. Look for it in Slack.")
    |> assert_has("#connect:not(.btn-primary)", text: "Send a test message")

    assert contact() == "sammy@example.org"
    assert [%{target: {:user, "sam@example.com"}}] = FakeNotifier.messages()

    # The email they sign in with is what counts without anything of one's own.
    FakeNotifier.recover()

    conn
    |> open()
    |> fill_in(@field, with: "Sam@example.com")
    |> click_button("Connect and send a test")
    |> assert_has("#slack-state", text: "Connected as Sam")

    assert contact() == nil
  end

  test "S63 own Slack details: a mistake keeps what worked before", %{conn: conn} do
    Accounts.set_slack!(user("sam@example.com"), %{slack_contact: "U0OLD", slack_user_id: "U0OLD"})

    unknown("U0NOBODY")

    conn =
      conn
      |> open()
      |> assert_has("#slack-state", text: "Connected as")
      |> fill_in(@field, with: "U0NOBODY")
      |> click_button("Connect and send a test")
      |> assert_has("#result.text-error",
        text: "Slack doesn't know that email or ID. Check it and try again."
      )
      |> assert_has("#contact.input-error")
      |> assert_has("#slack-state", text: "Connected as")
      |> screenshot("s63_refused.png")
      |> fill_in(@field, with: "two words")
      |> assert_has("#contact:not(.input-error)")
      |> click_button("Connect and send a test")
      |> assert_has("#result.text-error", text: "Type an email address, or a member ID")

    assert contact() == "U0OLD"
    FakeNotifier.fail("Slack: missing_scope")

    conn
    |> fill_in(@field, with: "U1")
    |> click_button("Connect and send a test")
    |> assert_has("#result.text-error",
      text: "The app can't check this on Slack. Contact support and give them this error."
    )
    |> assert_has("#result", text: "Slack: missing_scope")
    |> assert_has("#contact:not(.input-error)")

    assert contact() == "U0OLD"
    assert FakeNotifier.messages() == []
  end

  test "S63 own Slack details: connected, but the test isn't sent, also in a dry run", ctx do
    put_setting(:power_actions, :dry_run)
    FakeNotifier.fail("Slack: invalid_auth", &match?({:user, _}, &1))

    conn =
      ctx.conn
      |> open()
      |> click_button("Send a test message")
      |> assert_has("#result.text-error", text: "The test wasn't sent.")
      |> assert_has("#result", text: "Contact support and give them this error.")
      |> assert_has("#slack-state", text: "Connected as Sam")

    FakeNotifier.recover()

    conn
    |> click_button("Send a test message")
    |> assert_has("#result", text: "Test sent.")
  end

  test "S63 own Slack details: Slack can't be reached when the page opens", %{conn: conn} do
    FakeNotifier.fail("Slack: HTTP status 503")

    conn
    |> open()
    |> assert_has("#slack-state", text: "Not connected")
    |> assert_has("#result.text-error", text: "The app can't reach Slack.")
    |> assert_has("#connect:enabled")
  end

  test "S79 one's own warning time: the one in the settings until they choose", %{conn: conn} do
    put_setting(:warn_minutes, 20)

    conn =
      conn
      |> open()
      |> assert_has("#warn:has([value='20'][selected])")
      |> assert_has("#save-warn[disabled]")
      |> assert_has("#warn-result", text: "No changes to save.")
      |> select("Message me before an instance I locked or subscribed to stops",
        option: "2 hours before"
      )
      |> assert_has("#save-warn:enabled")

    assert sam().warn_minutes == nil

    conn
    |> click_button("Save")
    |> assert_has("#warn-result", text: "Saved. You get your message 2 hours before a stop.")
    |> assert_has("#save-warn[disabled]")
    |> screenshot("s79_warning_time.png")
    |> open()
    |> assert_has("#warn:has([value='120'][selected])")
    |> refute_has("#warn:has([value='20'])")

    assert sam().warn_minutes == 120
  end

  test "S76 lit for a change: one's own warning time", %{conn: conn} do
    label = "Message me before an instance I locked or subscribed to stops"

    conn
    |> open()
    |> select(label, option: "1 hour before")
    |> assert_has("#save-warn:enabled")
    |> select(label, option: "15 minutes before")
    |> assert_has("#save-warn[disabled]")
    |> assert_has("#warn-result", text: "No changes to save.")
  end

  test "S79 one's own warning time: it can be chosen before Slack is connected", %{conn: conn} do
    put_setting(:slack_bot_token, nil)

    conn
    |> open()
    |> assert_has("#slack-state", text: "Not connected")
    |> assert_has("#connect[disabled]")
    |> assert_has("#result", text: "The app isn't connected to Slack yet.")
    |> select("Message me before an instance I locked or subscribed to stops",
      option: "5 minutes before"
    )
    |> click_button("Save")
    |> assert_has("#warn-result", text: "Saved.")

    assert sam().warn_minutes == 5
  end

  test "S79 one's own warning time: nothing on the page moves", %{conn: conn} do
    unknown("sam@example.com")
    conn = open(conn)

    places =
      "JSON.stringify([...document.querySelectorAll('main section, main button, main input, main select')].map(el => { const {x, y, width, height} = el.getBoundingClientRect(); return [x, y, width, height] }))"

    before = evaluate_now(conn, places)

    conn =
      conn
      |> click_button("Connect and send a test")
      |> assert_has("#result.text-error")
      |> fill_in(@field, with: "U1")
      |> click_button("Connect and send a test")
      |> assert_has("#result", text: "Test sent.")
      |> select("Message me before an instance I locked or subscribed to stops",
        option: "1 hour before"
      )
      |> click_button("Save")
      |> assert_has("#warn-result", text: "Saved.")

    assert evaluate_now(conn, places) == before
  end

  defp evaluate_now(conn, script) do
    evaluate(conn, script, &send(self(), {:result, &1}))
    assert_received {:result, result}
    result
  end
end
