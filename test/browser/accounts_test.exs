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

  test "S48 check now: each account says how it went, and nothing moves", %{conn: conn} do
    account(name: "Broken", regions: ["eu-west-1", "eu-west-2"])
    account(name: "Working", account_ref: "222222222222")
    at("15:00")
    Tick.start()
    cloud_instance("i-2", account_ref: "222222222222")
    FakeProvider.fail([account_ref: "111111111111", region: "eu-west-2"], "AccessDenied")
    at("15:01")
    broken = ~s([data-account="111111111111"])
    working = ~s([data-account="222222222222"])

    conn = conn |> visit("/accounts") |> assert_has("[data-phx-main].phx-connected")
    before = places(conn)
    FakeProvider.hold(:list_instances)

    conn =
      conn
      |> click_button("Check Working")
      |> assert_has("#{working} [data-role=check]", text: "Checking")
      |> refute_has("#{broken} [data-role=check]", text: "Checking")

    assert places(conn) == before
    FakeProvider.release()

    conn =
      conn
      |> assert_has("#{working} [data-role=checked]", text: "Every region answered.")
      |> refute_has("#{broken} [data-role=checked]", text: "Checked")

    assert seen("i-2")

    conn =
      conn
      |> click_button("Check all")
      |> assert_has("#{broken} [data-role=checked]", text: "Can't read eu-west-2.")
      |> assert_has("#{broken} [data-region=eu-west-2]", text: "AccessDenied")
      |> assert_has("#{working} [data-role=checked]", text: "Every region answered.")
      |> screenshot("s48_check_all.png")

    assert places(conn) == before
  end

  test "S48 check now: one that never finishes says so", %{conn: conn} do
    account(name: "Main")
    Tick.start()
    FakeProvider.hold(:list_instances)

    conn =
      conn
      |> visit("/accounts")
      |> assert_has("[data-phx-main].phx-connected")
      |> click_button("Check Main")
      |> assert_has("[data-role=check]", text: "Checking")

    for pid <- Task.Supervisor.children(CloudScheduler.TaskSupervisor),
        do: Process.exit(pid, :kill)

    conn
    |> assert_has("[data-role=checked]", text: "The check didn't finish. Try again.")
    |> screenshot("s48_not_finished.png")

    FakeProvider.release()
  end

  # Where every button, link and row is.
  defp places(conn) do
    test = self()

    evaluate(
      conn,
      """
      [...document.querySelectorAll("main button, main a, main h2, main tr")]
        .map(el => el.getBoundingClientRect())
        .map(r => [r.x, r.y + window.scrollY, r.width, r.height].map(Math.round))
      """,
      &send(test, {:places, &1})
    )

    assert_receive {:places, places}
    assert length(places) >= 8
    places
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
