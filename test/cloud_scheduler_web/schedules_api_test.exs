defmodule CloudSchedulerWeb.SchedulesApiTest do
  use CloudSchedulerWeb.ConnCase

  alias CloudScheduler.Tick

  setup %{conn: conn} do
    # Nobody here has a special role.
    put_setting(:account_admin_emails, [])
    account()
    at("15:00")
    cloud_instance("i-1")
    Tick.start()
    conn = put_req_header(conn, "accept", "application/vnd.api+json")
    {:ok, conn: conn, path: "/api/instances/#{seen("i-1").id}"}
  end

  defp request(conn, method, path, body \\ nil, email \\ "sam@example.com") do
    conn =
      conn
      |> signed_in(email)
      |> put_req_header("content-type", "application/vnd.api+json")
      |> dispatch(@endpoint, method, path, body && Jason.encode!(body))

    {conn.status, if(conn.resp_body != "", do: Jason.decode!(conn.resp_body))}
  end

  defp attributes(attributes, more \\ %{}),
    do: %{data: Map.merge(%{type: "schedule", attributes: attributes}, more)}

  @weekdays %{cron: "0 9 * * 1-5", timezone: "Europe/London", run_minutes: 180}

  test "S16 any user edits: one creates a schedule and another edits it", ctx do
    {201, %{"data" => %{"id" => id, "attributes" => made}}} =
      request(ctx.conn, :post, ctx.path <> "/schedules", attributes(@weekdays))

    assert %{"last_edited_by_email" => "sam@example.com", "run_minutes" => 180} = made

    {200, %{"data" => %{"attributes" => edited}}} =
      request(
        ctx.conn,
        :patch,
        "/api/schedules/#{id}",
        attributes(%{run_minutes: 240}, %{id: id}),
        "alex@example.com"
      )

    assert %{"last_edited_by_email" => "alex@example.com", "run_minutes" => 240} = edited
    assert %{"cron" => "0 9 * * 1-5", "description" => "Weekdays, 09:00 to 13:00"} = edited
  end

  test "S59 a region's own time: also without a time zone in the request", ctx do
    {201, %{"data" => %{"attributes" => made}}} =
      request(ctx.conn, :post, ctx.path <> "/schedules", attributes(%{cron: "0 9 * * *"}))

    assert made["timezone"] == "Europe/Dublin"
  end

  test "S15 scheduled and ad hoc: the instance has its schedule and next start", ctx do
    request(ctx.conn, :post, ctx.path <> "/schedules", attributes(@weekdays))
    {status, _run} = request(ctx.conn, :post, ctx.path <> "/start", %{data: %{attributes: %{}}})
    assert status in 200..201
    assert open_run("i-1").stop_at == utc("18:00")

    for path <- [ctx.path, "/api/instances"] do
      {200, %{"included" => included}} =
        request(ctx.conn, :get, path <> "?include=schedules,open_run")

      assert %{"description" => "Weekdays, 09:00 to 12:00", "next_start_at" => next} =
               Enum.find(included, &(&1["type"] == "schedule"))["attributes"]

      assert next =~ "2026-01-06T09:00:00"
    end
  end

  test "schedules are listed and deleted, and mistakes explained", ctx do
    path = ctx.path <> "/schedules"

    {status, %{"errors" => [%{"detail" => detail}]}} =
      request(ctx.conn, :post, path, attributes(%{@weekdays | cron: "@daily"}))

    assert status in 400..499
    assert detail =~ "five"

    {201, %{"data" => %{"id" => id}}} = request(ctx.conn, :post, path, attributes(@weekdays))
    assert {200, %{"data" => [%{"id" => ^id}]}} = request(ctx.conn, :get, path)
    assert {status, _} = request(ctx.conn, :delete, "/api/schedules/#{id}")
    assert status in 200..204
    assert {200, %{"data" => []}} = request(ctx.conn, :get, path)
  end

  test "S34 follow the schedule: over the API", ctx do
    schedule("i-1", cron: "0 14 * * *")
    post = &request(ctx.conn, :post, ctx.path <> &1, %{data: %{attributes: &2}})
    post.("/start", %{stop_mode: "indefinite"})

    assert {status, %{"data" => %{"attributes" => %{"stop_at" => "2026-01-05T17:00:00" <> _}}}} =
             post.("/follow-schedule", %{})

    assert status in 200..201
    at("17:00")
    assert {status, %{"errors" => [%{"detail" => detail}]}} = post.("/follow-schedule", %{})
    assert status in 400..499
    assert detail =~ "No scheduled time is under way"
  end

  test "S36 once: made, shown and changed over the API", ctx do
    path = ctx.path <> "/schedules"
    once = %{start_at: "2026-01-05T16:00:00Z", timezone: "Europe/London", run_minutes: 60}

    {201, %{"data" => %{"id" => id, "attributes" => made}}} =
      request(ctx.conn, :post, path, attributes(once))

    assert %{"kind" => "once", "cron" => nil, "start_at" => "2026-01-05T16:00:00" <> _} = made
    assert %{"description" => "Monday 5 January, 16:00 to 17:00"} = made

    change = attributes(%{cron: "0 9 * * *"}, %{id: id})

    {200, %{"data" => %{"attributes" => changed}}} =
      request(ctx.conn, :patch, "/api/schedules/#{id}", change)

    assert %{"kind" => "repeating", "start_at" => nil, "cron" => "0 9 * * *"} = changed

    both = attributes(%{cron: "0 9 * * *", start_at: once.start_at}, %{id: id})
    assert {status, _errors} = request(ctx.conn, :patch, "/api/schedules/#{id}", both)
    assert status in 400..499
    assert {200, _} = request(ctx.conn, :delete, "/api/schedules/#{id}")

    # When it is over, only its run is left.
    {201, _} = request(ctx.conn, :post, path, attributes(once))
    tick_until("16:01")
    assert {200, %{"data" => [run]}} = request(ctx.conn, :get, ctx.path <> "/runs")
    assert %{"attributes" => %{"stop_at" => "2026-01-05T17:00:00" <> _}} = run
    tick_until("17:05")
    assert {200, %{"data" => []}} = request(ctx.conn, :get, path)
    assert {200, %{"data" => [_run]}} = request(ctx.conn, :get, ctx.path <> "/runs")
  end

  test "S37 once, refused: with a message over the API", ctx do
    path = ctx.path <> "/schedules"

    for {given, text} <- [
          {%{start_at: "2026-01-05T14:00:00Z"}, "has passed"},
          {%{start_at: "2026-01-06T14:00:00Z", cron: "0 9 * * *"}, "either"},
          {%{run_minutes: 60}, "either"}
        ] do
      assert {status, %{"errors" => [%{"detail" => detail}]}} =
               request(ctx.conn, :post, path, attributes(given))

      assert status in 400..499
      assert detail =~ text
    end

    assert {200, %{"data" => []}} = request(ctx.conn, :get, path)
  end

  test "S64 a lock: also in the API, for schedules and for the instance", ctx do
    put_setting(:account_admin_emails, ["boss@example.com"])

    {201, %{"data" => %{"id" => id}}} =
      request(ctx.conn, :post, ctx.path <> "/schedules", attributes(@weekdays))

    run = fn attributes -> %{data: %{attributes: attributes}} end
    {201, _run} = request(ctx.conn, :post, ctx.path <> "/start", run.(%{}))
    {201, locked} = request(ctx.conn, :post, ctx.path <> "/lock", run.(%{}))
    assert locked["data"]["attributes"]["locked_by_email"] == "sam@example.com"

    stop = &request(ctx.conn, :post, ctx.path <> "/extend", run.(&2), &1)
    remove = &request(ctx.conn, :delete, "/api/schedules/#{id}#{&2}", nil, &1)

    for email <- ["alex@example.com", "boss@example.com"] do
      assert {400, %{"errors" => [%{"detail" => detail}]}} = stop.(email, %{minutes: 60})
      assert detail =~ "sam@example.com has locked"
      assert {400, _error} = remove.(email, "")
    end

    assert {400, _error} = stop.("alex@example.com", %{minutes: 60, override_lock: true})
    assert {400, _error} = remove.("alex@example.com", "?override_lock=true")
    assert {201, _run} = stop.("boss@example.com", %{minutes: 60, override_lock: true})
    assert {200, _removed} = remove.("boss@example.com", "?override_lock=true")
    assert {201, _instance} = request(ctx.conn, :post, ctx.path <> "/unlock", run.(%{}))
    assert {201, _run} = stop.("alex@example.com", %{minutes: 60})
  end

  test "S99 subscribing: also in the API, and everyone only sees their own", ctx do
    post = fn email, action, attributes ->
      request(ctx.conn, :post, "#{ctx.path}/#{action}", %{data: %{attributes: attributes}}, email)
    end

    own = fn email ->
      {200, read} = request(ctx.conn, :get, ctx.path, nil, email)
      Map.take(read["data"]["attributes"], ["subscribed", "unsubscribe_on_stop"])
    end

    [sam, alex] = ["sam@example.com", "alex@example.com"]
    {201, _run} = post.(sam, "start", %{})
    {201, _locked} = post.(sam, "lock", %{})
    assert own.(alex) == %{"subscribed" => false, "unsubscribe_on_stop" => true}

    # Someone else's lock keeps nobody from it.
    assert {201, %{"data" => %{"attributes" => now}}} = post.(alex, "subscribe", %{})
    assert %{"subscribed" => true, "unsubscribe_on_stop" => true} = now
    assert {201, _instance} = post.(alex, "unsubscribe-on-stop", %{unsubscribe_on_stop: false})
    assert own.(alex) == %{"subscribed" => true, "unsubscribe_on_stop" => false}

    {200, sams} = request(ctx.conn, :get, ctx.path, nil, sam)
    assert %{"subscribed" => false, "unsubscribe_on_stop" => true} = sams["data"]["attributes"]
    refute Jason.encode!(sams) =~ alex

    assert {400, %{"errors" => [%{"detail" => detail}]}} =
             post.(sam, "unsubscribe-on-stop", %{unsubscribe_on_stop: false})

    assert detail =~ "You aren't subscribed"

    # Nobody can do it for someone else.
    assert {400, _error} = post.(sam, "subscribe", %{user_id: "x"})
    assert {201, _instance} = post.(alex, "unsubscribe", %{})
    assert own.(alex) == %{"subscribed" => false, "unsubscribe_on_stop" => true}
  end

  test "S74 take time off: also in the API", ctx do
    extend =
      &request(ctx.conn, :post, ctx.path <> "/extend", %{data: %{attributes: %{minutes: &1}}})

    {201, _run} =
      request(ctx.conn, :post, ctx.path <> "/start", %{data: %{attributes: %{minutes: 180}}})

    assert {201, _run} = extend.(-60)
    assert {400, %{"errors" => [%{"detail" => detail}]}} = extend.(-600)
    assert detail =~ "already passed"
  end

  test "S71 unlock when it stops: also in the API", ctx do
    put_setting(:account_admin_emails, ["boss@example.com"])
    [holder, other, admin] = ["sam@example.com", "alex@example.com", "boss@example.com"]
    known = %{override_lock: true}

    post = fn email, action, attributes ->
      body = %{data: %{attributes: attributes}}
      request(ctx.conn, :post, "#{ctx.path}/#{action}", body, email)
    end

    {201, _run} = post.(holder, "start", %{})
    {201, locked} = post.(holder, "lock", %{})
    assert %{"unlock_on_stop" => true} = locked["data"]["attributes"]

    keep = %{unlock_on_stop: false}
    assert {400, _error} = post.(other, "unlock-on-stop", Map.merge(keep, known))
    assert {400, _error} = post.(admin, "unlock-on-stop", keep)
    assert {201, _instance} = post.(admin, "unlock-on-stop", Map.merge(keep, known))
    {201, _run} = post.(holder, "stop", %{})

    {200, read} = request(ctx.conn, :get, ctx.path)

    assert %{
             "observed_state" => "stopped",
             "locked_by_email" => ^holder,
             "unlock_on_stop" => false
           } = read["data"]["attributes"]

    assert {400, %{"errors" => [%{"detail" => detail}]}} = post.(other, "start", known)
    assert detail =~ "sam@example.com has locked"
    assert {400, _error} = post.(admin, "start", %{})
    assert {201, _run} = post.(admin, "start", known)
    assert {201, _run} = post.(holder, "stop", %{})
    assert {201, _run} = post.(holder, "start", %{})

    assert {400, _error} = post.(other, "unlock", known)
    assert {400, _error} = post.(admin, "unlock", %{})
    assert {201, unlocked} = post.(admin, "unlock", known)
    assert unlocked["data"]["attributes"]["locked_by_email"] == nil
  end
end
