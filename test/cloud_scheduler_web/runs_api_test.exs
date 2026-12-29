defmodule CloudSchedulerWeb.RunsApiTest do
  use CloudSchedulerWeb.ConnCase

  alias CloudScheduler.{FakeProvider, Tick}

  setup %{conn: conn} do
    account()
    at("14:59")
    cloud_instance("i-1")
    Tick.start()
    at("15:00")

    conn =
      conn
      |> signed_in()
      |> put_req_header("accept", "application/vnd.api+json")
      |> put_req_header("content-type", "application/vnd.api+json")

    {:ok, conn: conn, path: "/api/instances/#{seen("i-1").id}"}
  end

  defp send_json(conn, path, attributes \\ %{}) do
    conn = post(conn, path, Jason.encode!(%{data: %{attributes: attributes}}))
    {conn.status, json_response(conn, conn.status)}
  end

  defp run({status, %{"data" => %{"type" => "run", "attributes" => run}}})
       when status in 200..201,
       do: run

  defp refusal({status, %{"errors" => [%{"detail" => detail}]}}) when status in 400..499,
    do: detail

  test "S11 start and stop now: over the API, with the user in the history", ctx do
    assert %{"status" => "running", "stop_at" => "2026-01-05T18:00:00" <> _} =
             run(send_json(ctx.conn, ctx.path <> "/start"))

    assert %{"end_reason" => "user_stop"} = run(send_json(ctx.conn, ctx.path <> "/stop"))
    assert length(FakeProvider.calls(:start)) == 1 and length(FakeProvider.calls(:stop)) == 1

    assert [%{"attributes" => run}] =
             (ctx.conn |> get(ctx.path <> "/runs") |> json_response(200))["data"]

    assert %{"last_touched_by_email" => "sam@example.com", "status" => "ended"} = run
    assert refusal(send_json(ctx.conn, ctx.path <> "/stop")) =~ "isn't running"
  end

  test "S5 indefinite: the API returns it with no stop time", ctx do
    send_json(ctx.conn, ctx.path <> "/start")
    run = run(send_json(ctx.conn, ctx.path <> "/stop-time", %{stop_mode: "indefinite"}))
    assert run["stop_mode"] == "indefinite"
    assert run["stop_at"] == nil

    body = ctx.conn |> get(ctx.path <> "?include=open_run") |> json_response(200)

    assert [%{"attributes" => %{"stop_mode" => "indefinite", "stop_at" => nil}}] =
             body["included"]
  end

  test "S8 shorten: over the API", ctx do
    send_json(ctx.conn, ctx.path <> "/start")
    send_json(ctx.conn, ctx.path <> "/stop-time", %{stop_at: "2026-01-05T17:00:00+01:00"})
    tick_until("16:05")
    assert sent(:stop) == ["16:00"]
  end

  test "S9 time in the past: the API refuses with a clear message", ctx do
    send_json(ctx.conn, ctx.path <> "/start")
    result = send_json(ctx.conn, ctx.path <> "/stop-time", %{stop_at: "2026-01-05T14:00:00Z"})
    assert refusal(result) =~ "has already passed"
    assert open_run("i-1").stop_at == utc("18:00")
  end

  test "a start can have a length, and an instance that doesn't exist is a 404", ctx do
    assert %{"stop_at" => "2026-01-05T15:30:00" <> _} =
             run(send_json(ctx.conn, ctx.path <> "/start", %{minutes: 30}))

    missing = "/api/instances/#{Ash.UUID.generate()}/start"
    assert {404, _} = send_json(ctx.conn, missing)
  end

  test "the runs list is capped at 100 per page, however large page[limit] is" do
    id = seen("i-1").id
    user = CloudScheduler.Factory.user()

    # More than a page of runs.
    for _ <- 1..101 do
      {:ok, _} = CloudScheduler.Scheduling.start_run(id, %{minutes: 60}, actor: user)
      {:ok, _} = CloudScheduler.Scheduling.stop_run(id, %{}, actor: user)
    end

    conn =
      Phoenix.ConnTest.build_conn()
      |> signed_in()
      |> put_req_header("accept", "application/vnd.api+json")

    for query <- ["", "?page[limit]=100000"] do
      c = get(conn, "/api/instances/#{id}/runs" <> query)
      assert c.status == 200
      assert length(json_response(c, 200)["data"]) == 100
    end

    # A smaller page is still honoured.
    c = get(conn, "/api/instances/#{id}/runs?page[limit]=5")
    assert length(json_response(c, 200)["data"]) == 5
  end
end
