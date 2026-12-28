defmodule CloudSchedulerWeb.Browser.AccountsTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{FakeProvider, Tick}

  @moduletag :capture_log

  test "S30 one account fails: its error shows and the other works", %{conn: conn} do
    account(name: "Broken")
    account(name: "Working", account_ref: "222222222222")
    cloud_instance("i-2", state: :running, account_ref: "222222222222")
    FakeProvider.fail([account_ref: "111111111111"], "Can't assume the role: AccessDenied")
    Tick.start()

    conn
    |> visit("/accounts")
    |> assert_has(~s([data-account="111111111111"] [data-role=error]),
      text: "Can't assume the role: AccessDenied"
    )
    |> refute_has(~s([data-account="222222222222"] [data-role=error]), text: "Can't")
    |> assert_has("time", count: 2)
    |> screenshot("s30_one_account_fails.png")
    |> click_link("Instances")
    |> assert_has(~s([data-instance="i-2"]), text: "Running")
  end

  @tag browser_context_opts: [
         locale: "en-US",
         timezone_id: "Europe/London",
         extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
       ]
  test "S47 last update: from polling or EventBridge, on a 24-hour clock", %{conn: conn} do
    account()
    account(name: "Broken", account_ref: "222222222222")
    cloud_instance("i-1")
    FakeProvider.fail([account_ref: "222222222222"], "AccessDenied")
    at("14:30")
    Tick.start()

    conn =
      conn
      |> visit("/accounts")
      |> assert_has("[data-phx-main].phx-connected")
      |> assert_has("[data-account='111111111111'] [data-role=update]", text: "14:30")
      |> assert_has("[data-account='111111111111'] [data-role=source]",
        text: "Polling",
        exact: true
      )
      |> assert_has("[data-account='222222222222'] [data-role=source]", text: "Polling failed")
      |> refute_has("time", text: "PM")

    at("14:31")
    event_arrives("i-1")

    conn
    |> assert_has("[data-account='111111111111'] [data-role=update]", text: "14:31")
    |> assert_has("[data-account='111111111111'] [data-role=source]", text: "EventBridge")
    |> screenshot("s47_last_update.png")
  end

  test "S32 accounts are restricted: others get no link and an explanation", %{conn: conn} do
    account()
    put_setting(:account_admin_emails, ["boss@example.com"])
    FakeProvider.fail([], "AccessDenied")
    Tick.start()

    conn
    |> visit("/")
    |> assert_has("[data-phx-main].phx-connected")
    |> assert_has("#problems", text: "Can't read Main eu-west-1")
    |> refute_has("a", text: "Accounts")
    |> refute_has("a", text: "See what went wrong")
    |> screenshot("s32_no_accounts_link.png")
    |> visit("/accounts")
    |> assert_has("body", text: "Only some people can see accounts")
    |> screenshot("s32_accounts_refused.png")
  end

  test "an account can be added, with mistakes explained", %{conn: conn} do
    cloud_instance("i-1")

    conn =
      conn
      |> visit("/")
      |> assert_has("[data-phx-main].phx-connected")
      |> click_link("Add one")
      |> fill_in("Name", with: "Main")
      |> fill_in("AWS account number", with: "111111111111")
      |> fill_in("Role ARN", with: "arn:aws:iam::999999999999:role/scheduler")
      |> fill_in("Regions, with commas between", with: "eu-west-1, eu-west-2")
      |> click_button("Save")
      |> assert_has("#account-form", text: "belongs to a different account")
      |> screenshot("account_mistake.png")
      |> fill_in("Role ARN", with: "arn:aws:iam::111111111111:role/scheduler")
      |> click_button("Save")
      |> assert_has("h2", text: "Main")
      |> assert_has("[data-region]", count: 2)
      |> assert_has("dd", text: "environment, client")

    Tick.run()

    conn
    |> click_link("Instances")
    |> assert_has(~s([data-instance="i-1"]))
  end
end
