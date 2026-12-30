defmodule CloudSchedulerWeb.AccountAdminsTest do
  use CloudSchedulerWeb.ConnCase

  import Phoenix.LiveViewTest

  @moduletag :capture_log

  setup do
    {:ok, account: account(name: "Secret account")}
  end

  defp paths(account),
    do: [
      "/accounts",
      "/accounts/new",
      "/accounts/#{account.id}/edit",
      "/accounts/#{account.id}/events"
    ]

  test "S32 accounts are restricted: only listed people can open them", ctx do
    put_setting(:account_admin_emails, ["Boss@Example.com"])

    for path <- paths(ctx.account) do
      {403, _headers, body} =
        assert_error_sent(403, fn -> ctx.conn |> signed_in() |> get(path) end)

      assert body =~ "Only some people can see accounts"
      refute body =~ "Secret account"
      assert ctx.conn |> signed_in("boss@example.com") |> get(path) |> html_response(200)
    end

    # Everything else stays open to everyone who is signed in.
    assert ctx.conn |> signed_in() |> get("/") |> html_response(200)
  end

  test "S32 accounts are restricted: nobody is let in when the list is empty", ctx do
    put_setting(:account_admin_emails, [])

    for path <- paths(ctx.account),
        do: assert_error_sent(403, fn -> ctx.conn |> signed_in() |> get(path) end)
  end

  test "S52 settings are restricted: only listed people can open them", ctx do
    put_setting(:account_admin_emails, ["boss@example.com"])

    {403, _headers, body} =
      assert_error_sent(403, fn -> ctx.conn |> signed_in() |> get("/settings") end)

    assert body =~ "Only some people can see accounts and settings"
    refute ctx.conn |> signed_in() |> get("/") |> html_response(200) =~ ~s(href="/settings")
    page = ctx.conn |> signed_in("boss@example.com") |> get("/settings")
    assert html_response(page, 200) =~ ~s(href="/settings")

    json =
      ctx.conn
      |> signed_in("boss@example.com")
      |> put_req_header("accept", "application/vnd.api+json")

    assert get(json, "/api/settings").status == 404

    put_setting(:account_admin_emails, [])
    assert {:error, {:redirect, %{to: "/settings"}}} = live(page)
  end

  test "S70 the list's settings: only listed people can open them", ctx do
    put_setting(:account_admin_emails, ["boss@example.com"])
    assert_error_sent(403, fn -> ctx.conn |> signed_in() |> get("/settings/list") end)
    page = ctx.conn |> signed_in("boss@example.com") |> get("/settings/list")
    assert html_response(page, 200) =~ "Instances list settings"
    put_setting(:account_admin_emails, [])
    assert {:error, {:redirect, %{to: "/settings/list"}}} = live(page)
  end

  test "S32 accounts are restricted: a live connection is checked too", ctx do
    page = ctx.conn |> signed_in("sam@example.com") |> get("/accounts")
    assert html_response(page, 200)
    put_setting(:account_admin_emails, [])
    assert {:error, {:redirect, %{to: "/accounts"}}} = live(page)
  end

  test "S62 the event log: only for people who may open the accounts", ctx do
    path = "/accounts/#{ctx.account.id}/events"
    page = ctx.conn |> signed_in("sam@example.com") |> get(path)
    assert html_response(page, 200) =~ "Events of Secret account"
    put_setting(:account_admin_emails, ["boss@example.com"])
    assert {:error, {:redirect, %{to: "/accounts"}}} = live(page)

    refused =
      assert_error_sent(403, fn -> ctx.conn |> signed_in("sam@example.com") |> get(path) end)

    refute elem(refused, 2) =~ "Secret account"
  end

  test "S51 settings: fewer days for the event log are never saved without asking", ctx do
    put_setting(:account_admin_emails, ["sam@example.com"])
    put_setting(:event_log_days, 30)
    {:ok, view, _html} = ctx.conn |> signed_in("sam@example.com") |> live("/settings")

    # A quick click on Save can arrive before the page knows that the number is lower.
    render_change(view, "change", %{"_target" => ["event_log_days"], "event_log_days" => "7"})
    render_click(view, "save")
    assert_push_event(view, "confirm:ask", %{id: "days-modal"})
    assert CloudScheduler.Settings.event_log_days() == 30

    # Saying yes to 7 is no yes to 2.
    render_change(view, "change", %{"_target" => ["event_log_days"], "event_log_days" => "2"})
    render_click(view, "save", %{"days" => "7"})
    assert CloudScheduler.Settings.event_log_days() == 30
    render_click(view, "save", %{"days" => "2"})
    assert CloudScheduler.Settings.event_log_days() == 2
  end

  test "S88 the history: a yes for one number of days is no yes for the other", ctx do
    put_setting(:account_admin_emails, ["sam@example.com"])
    put_setting(:event_log_days, 30)
    put_setting(:run_history_days, 30)
    {:ok, view, _html} = ctx.conn |> signed_in("sam@example.com") |> live("/settings")

    for name <- ["event_log_days", "run_history_days"],
        do: render_change(view, "change", %{"_target" => [name], name => "7"})

    render_click(view, "save", %{"days" => "7"})
    render_click(view, "save", %{"run_days" => "7"})
    assert CloudScheduler.Settings.event_log_days() == 30
    assert CloudScheduler.Settings.run_history_days() == 30

    render_click(view, "save", %{"days" => "7", "run_days" => "7"})
    assert CloudScheduler.Settings.event_log_days() == 7
    assert CloudScheduler.Settings.run_history_days() == 7
  end

  test "S32 accounts are restricted: the API gives nothing away about them", ctx do
    cloud_instance("i-1")
    CloudScheduler.Inventory.Poller.poll_all()
    conn = ctx.conn |> signed_in() |> put_req_header("accept", "application/vnd.api+json")

    for path <- ["/api/accounts", "/api/cloud_accounts", "/api/events", "/api/event_records"],
        do: assert(get(conn, path).status == 404)

    included = get(conn, "/api/instances?include=account")
    refute included.resp_body =~ "Secret account"
    refute included.resp_body =~ "role/scheduler"
  end

  test "S32 accounts are restricted: API filters and errors don't reveal them", ctx do
    at("15:00")
    cloud_instance("i-1", state: :running)
    CloudScheduler.Tick.start()
    conn = ctx.conn |> signed_in() |> put_req_header("accept", "application/vnd.api+json")

    for filter <- ["account][role_arn][contains]=role", "account][name]=Secret account"] do
      assert get(conn, "/api/instances?filter[" <> URI.encode(filter)).status == 400
    end

    refute get(conn, "/api/instances").resp_body =~ ctx.account.id

    arn = ctx.account.role_arn
    CloudScheduler.FakeProvider.fail([], "Can't assume #{arn}: AccessDenied for 111111111111")
    tick_until("18:15")
    assert %{power_error: "Can't assume " <> _ = error} = seen("i-1")
    assert error =~ "AccessDenied"

    page = conn |> put_req_header("accept", "text/html") |> get("/instances/#{seen("i-1").id}")
    assert html_response(page, 200) =~ "AccessDenied"

    for text <- [page.resp_body, get(conn, "/api/instances").resp_body] do
      refute text =~ "role/scheduler"
      refute text =~ "111111111111"
    end
  end
end
