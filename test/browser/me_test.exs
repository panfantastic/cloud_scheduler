defmodule CloudSchedulerWeb.Browser.MeTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Accounts, FakeNotifier}

  @moduletag :capture_log
  @moduletag browser_context_opts: [
               timezone_id: "Europe/London",
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  defp open(conn) do
    conn
    |> visit("/")
    |> click_link("Your details")
    |> assert_has("h1", text: "Your details")
    |> assert_has("[data-phx-main].phx-connected")
  end

  defp contact, do: Accounts.get_user!("sam@example.com").slack_contact

  test "S63 own Slack details: saved once Slack knows them, and used for warnings", ctx do
    at("09:00")

    conn =
      ctx.conn
      |> open()
      |> assert_has("main", text: "You are signed in as sam@example.com")
      |> assert_has("#save[disabled]")
      |> assert_has("#result", text: "No changes to save.")
      |> fill_in("Your email or member ID on Slack", with: "sammy@example.org")
      |> click_button("Send a test message")
      |> assert_has("#result.text-error", text: "Save what you typed first.")
      |> click_button("Save")
      |> assert_has("#result", text: "Saved. Slack knows you as Sammy.")
      |> assert_has("#save[disabled]")
      |> screenshot("s63_saved.png")

    assert contact() == "sammy@example.org"
    assert FakeNotifier.messages() == []

    conn
    |> click_button("Send a test message")
    |> assert_has("#result", text: "Sent. In Slack, look under Apps")

    assert [%{target: {:user, "sam@example.com"}, message: "This is a test" <> _}] =
             FakeNotifier.messages()
  end

  test "S63 own Slack details: nothing is saved when Slack doesn't know them", %{conn: conn} do
    FakeNotifier.fail(:not_found, &match?({:find, _}, &1))
    Accounts.set_slack!(user("sam@example.com"), %{slack_contact: "U0OLD"})

    conn =
      conn
      |> open()
      |> fill_in("Your email or member ID on Slack", with: "U0NOBODY")
      |> click_button("Save")
      |> assert_has("#result.text-error", text: "Nobody on Slack has the member ID U0NOBODY.")
      |> screenshot("s63_refused.png")
      |> fill_in("Your email or member ID on Slack", with: "two words")
      |> click_button("Save")
      |> assert_has("#result.text-error", text: "Type an email address, or a member ID")

    assert contact() == "U0OLD"
    FakeNotifier.fail("Slack: missing_scope")

    conn =
      conn
      |> fill_in("Your email or member ID on Slack", with: "U1")
      |> click_button("Save")
      |> assert_has("#result.text-error",
        text: "Contact support and give them this error. Slack: missing_scope"
      )
      |> fill_in("Your email or member ID on Slack", with: "")

    # Going back to one's own email is always possible.
    FakeNotifier.fail(:not_found)

    conn
    |> click_button("Save")
    |> assert_has("#result", text: "Saved, but nobody on Slack has the email sam@example.com.")

    assert contact() == nil
  end

  test "S63 own Slack details: a test message is sent in a dry run too, and can fail", ctx do
    put_setting(:power_actions, :dry_run)

    conn =
      ctx.conn
      |> open()
      |> click_button("Send a test message")
      |> assert_has("#result", text: "Sent.")

    # Saved in another tab.
    Accounts.set_slack!(Accounts.get_user!("sam@example.com"), %{slack_contact: "U7"})

    conn =
      conn
      |> click_button("Send a test message")
      |> assert_has("#result.text-error", text: "Save what you typed first.")
      |> fill_in("Your email or member ID on Slack", with: "U7")

    FakeNotifier.fail("sam@example.com isn't on Slack")

    conn =
      conn
      |> click_button("Send a test message")
      |> assert_has("#result.text-error", text: "Type the email or member ID that you have")

    FakeNotifier.fail("Slack: invalid_auth")

    conn
    |> click_button("Send a test message")
    |> assert_has("#result.text-error", text: "Contact support and give them this error.")
    |> screenshot("s63_not_sent.png")
  end

  test "S76 lit for a change: Save on one's own details, and to ask Slack again", %{conn: conn} do
    Accounts.set_slack!(user("sam@example.com"), %{slack_contact: "U7"})
    label = "Your email or member ID on Slack"

    conn =
      conn
      |> open()
      |> assert_has("#save[disabled]")
      |> fill_in(label, with: "U8")
      |> assert_has("#save:enabled")
      |> fill_in(label, with: "U7")
      |> assert_has("#save[disabled]")
      |> assert_has("#result", text: "No changes to save.")

    # Slack didn't know them, and may do so by now. Saving asks again.
    FakeNotifier.fail("sam@example.com isn't on Slack")

    conn =
      conn
      |> click_button("Send a test message")
      |> assert_has("#result.text-error")
      |> assert_has("#save:enabled")

    FakeNotifier.recover()

    conn
    |> click_button("Save")
    |> assert_has("#result", text: "Saved. Slack knows you as")
    |> assert_has("#save[disabled]")
  end

  test "S63 own Slack details: says so when the app isn't connected to Slack", %{conn: conn} do
    put_setting(:slack_bot_token, nil)
    conn |> open() |> assert_has("#no-slack") |> refute_has("#contact")
  end
end
