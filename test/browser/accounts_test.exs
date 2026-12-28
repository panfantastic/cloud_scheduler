defmodule CloudSchedulerWeb.Browser.AccountsTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{FakeEventSource, FakeProvider, Inventory, Tick}
  alias CloudScheduler.Inventory.{EventListener, EventQueues}

  @moduletag :capture_log

  @queue_name "SQS event queue name (leave empty for polling only)"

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
    assert [gap, gap, gap] = gaps(conn)
    assert gap >= 12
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

  test "S53 an account's queue: named on its form, and then its events show", %{conn: conn} do
    account(regions: ["eu-west-1", "eu-west-2"])
    cloud_instance("i-1", region: "eu-west-2")
    at("14:30")
    Tick.start()

    conn =
      conn
      |> visit("/accounts")
      |> assert_has("[data-phx-main].phx-connected")
      |> refute_has("dt", text: "Event queue")
      |> click_link("Edit Main")
      |> fill_in(@queue_name, with: "arn:aws:sqs:eu-west-1:111111111111:scheduler")
      |> click_button("Save")
      |> assert_has("#account-form", text: "must be only the queue's name")
      |> screenshot("s53_mistake.png")
      |> fill_in(@queue_name, with: "scheduler")
      |> click_button("Save")
      |> assert_has("dd", text: "scheduler, in every region")

    at("14:31")

    FakeEventSource.send_events("arn:aws:sqs:eu-west-2:111111111111:scheduler", [
      FakeEventSource.event("111111111111", "eu-west-2", "i-1")
    ])

    read_queues()

    conn
    |> assert_has("[data-region=eu-west-2] [data-role=source]", text: "EventBridge")
    |> assert_has("[data-region=eu-west-2] [data-role=update]", text: "14:31")
    |> assert_has("[data-region=eu-west-1] [data-role=source]", text: "Polling", exact: true)
  end

  test "S54 a queue can't be read: said for that region only, and nothing moves", %{conn: conn} do
    account(regions: ["eu-west-1", "eu-west-2"], event_queue_name: "scheduler")
    cloud_instance("i-1", region: "eu-west-2")
    Tick.start()

    conn = conn |> visit("/accounts") |> assert_has("[data-phx-main].phx-connected")
    before = places(conn)

    FakeEventSource.fail(
      "QueueDoesNotExist: The specified queue does not exist.",
      "arn:aws:sqs:eu-west-2:111111111111:scheduler"
    )

    read_queues()

    conn =
      conn
      |> assert_has("[data-region=eu-west-2] [data-role=error]",
        text: "The specified queue does not exist. Polling carries on."
      )
      |> refute_has("[data-region=eu-west-1] [data-role=error]", text: "Can't")
      |> assert_has("[data-region=eu-west-2] [data-role=source]", text: "Polling", exact: true)
      |> screenshot("s54_queue_error.png")

    assert places(conn) == before

    conn =
      conn
      |> click_link("Instances")
      |> assert_has(~s([data-instance="i-1"]), text: "Stopped")
      |> refute_has(~s([data-instance="i-1"]), text: "Can't reach AWS")
      |> refute_has("#problems", text: "Can't reach")
      |> click_link("Accounts")
      |> assert_has("[data-region=eu-west-2] [data-role=error]", text: "Can't read")

    FakeEventSource.recover()
    read_queues()
    conn |> refute_has("[data-role=error]", text: "Can't")
  end

  defp read_queues, do: for(queue <- EventQueues.all(), do: EventListener.turn(queue))

  # Between each pair of buttons that are side by side: at the top, and on each account.
  defp gaps(conn) do
    test = self()

    evaluate(
      conn,
      """
      ["#check-all", ...[...document.querySelectorAll("[data-role=check]")].map(el => "#" + el.id)]
        .map(id => document.querySelector(id))
        .map(el => el.nextElementSibling.getBoundingClientRect().x - el.getBoundingClientRect().right)
        .map(Math.round)
      """,
      &send(test, {:gaps, &1})
    )

    assert_receive {:gaps, gaps}
    gaps
  end

  # Where every button, link and row is.
  defp places(conn, what \\ "main button, main a, main h2, main tr", least \\ 8) do
    test = self()

    evaluate(
      conn,
      """
      [...document.querySelectorAll("#{what}")]
        .map(el => el.getBoundingClientRect())
        .map(r => [r.x, r.y + window.scrollY, r.width, r.height].map(Math.round))
      """,
      &send(test, {:places, &1})
    )

    assert_receive {:places, places}
    assert length(places) >= least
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
    |> assert_has("#problems",
      text: "Can't reach AWS, state is out of date, contact support. Affected: Main eu-west-1"
    )
    |> refute_has("a", text: "Accounts")
    |> refute_has("a", text: "See what went wrong")
    |> screenshot("s32_no_accounts_link.png")
    |> visit("/accounts")
    |> assert_has("body", text: "Only some people can see accounts")
    |> screenshot("s32_accounts_refused.png")
  end

  test "S56 checked before it is saved: nothing is stored until AWS answers", %{conn: conn} do
    cloud_instance("i-1")
    FakeProvider.fail([], "Can't assume arn:aws:iam::111111111111:role/typo: AccessDenied")
    FakeProvider.hold(:list_instances)

    conn =
      conn
      |> visit("/accounts/new")
      |> assert_has("[data-phx-main].phx-connected")
      |> fill_in("Name", with: "Main")
      |> fill_in("AWS account number", with: "111111111111")
      |> fill_in("Role ARN", with: "arn:aws:iam::111111111111:role/typo")
      |> fill_in("Regions, with commas between", with: "eu-west-1")

    before = places(conn, "#account-form input, #account-form a, #account-form button", 9)

    conn =
      conn
      |> click_button("Save")
      |> assert_has("#account-check", text: "Checking this with AWS before it is saved.")
      |> assert_has("#save-account[disabled]")
      |> screenshot("s56_checking.png")

    FakeProvider.release()

    conn =
      conn
      |> assert_has("#account-check", text: "Nothing was saved.")
      |> assert_has("#account-check", text: "Can't read eu-west-1: Can't assume")
      |> assert_has("#save-account:not([disabled])")
      |> screenshot("s56_refused.png")

    assert places(conn, "#account-form input, #account-form a, #account-form button", 9) == before
    assert Inventory.list_accounts!() == []
    FakeProvider.recover()

    conn
    |> fill_in("Role ARN", with: "arn:aws:iam::111111111111:role/scheduler")
    |> click_button("Save")
    |> assert_has("h2", text: "Main")
    |> assert_has("[data-role=checked]", text: "Every region answered.")
    |> assert_has("[data-region=eu-west-1] [data-role=source]", text: "Polling")

    assert [%{role_arn: "arn:aws:iam::111111111111:role/scheduler"}] = Inventory.list_accounts!()
    assert seen("i-1")
  end

  test "S56 checked before it is saved: a broken account can still be renamed, and left", %{
    conn: conn
  } do
    account()
    FakeProvider.fail([], "AccessDenied")
    Tick.start()

    conn =
      conn
      |> visit("/accounts")
      |> assert_has("[data-phx-main].phx-connected")
      |> click_link("Edit Main")
      |> fill_in("Name", with: "Broken")
      |> click_button("Save")
      |> assert_has("h2", text: "Broken")

    # It would work now, so only leaving keeps it from being saved.
    FakeProvider.recover()
    FakeProvider.hold(:list_instances)

    conn =
      conn
      |> click_link("Edit Broken")
      |> fill_in("Regions, with commas between", with: "eu-west-1, eu-west-2")
      |> click_button("Save")
      |> assert_has("#account-check", text: "Checking")
      |> click_link("Cancel")
      |> assert_has("h2", text: "Broken")

    FakeProvider.release()
    conn |> click_link("Edit Broken") |> refute_has("#account-check p")
    assert [%{name: "Broken", regions: ["eu-west-1"]}] = Inventory.list_accounts!()
  end

  test "S56 checked before it is saved: not over someone else's change", %{conn: conn} do
    account = account()

    conn =
      conn
      |> visit("/accounts/#{account.id}/edit")
      |> assert_has("[data-phx-main].phx-connected")
      |> fill_in("Regions, with commas between", with: "eu-west-1, eu-west-2")

    role = "arn:aws:iam::111111111111:role/new"
    Inventory.update_account!(account, %{role_arn: role})

    conn
    |> click_button("Save")
    |> assert_has("#account-check", text: "Someone else has changed this account.")

    assert [%{role_arn: ^role, regions: ["eu-west-1"]}] = Inventory.list_accounts!()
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
