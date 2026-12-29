defmodule CloudSchedulerWeb.ApiFuzzTest do
  @moduledoc """
  Throws generated bodies and query strings at the JSON API. The rule for every one: a
  clean 4xx, never a 500 and never a crash. The hand-picked cases in the first report
  become a property here, so a new field or filter can't quietly open a hole.
  """
  use CloudSchedulerWeb.ConnCase
  use ExUnitProperties

  alias CloudScheduler.Tick

  setup %{conn: conn} do
    put_setting(:account_admin_emails, [])
    account()
    at("15:00")
    cloud_instance("i-1")
    Tick.start()

    conn =
      conn
      |> signed_in("sam@example.com")
      |> put_req_header("accept", "application/vnd.api+json")
      |> put_req_header("content-type", "application/vnd.api+json")

    {:ok, conn: conn, id: seen("i-1").id}
  end

  # Any JSON scalar, the sort a client could send for an attribute.
  defp json_scalar do
    one_of([
      integer(),
      boolean(),
      constant(nil),
      float(),
      string(:printable, max_length: 120)
    ])
  end

  defp attributes do
    values = one_of([json_scalar(), list_of(json_scalar(), max_length: 5)])

    optional_map(%{
      "cron" => values,
      "timezone" => values,
      "run_minutes" => values,
      "stop_at" => values,
      "stop_mode" => values,
      "made_up" => values
    })
  end

  defp post_schedule(conn, id, body) do
    conn
    |> dispatch(@endpoint, :post, "/api/instances/#{id}/schedules", Jason.encode!(body))
    |> Map.fetch!(:status)
  end

  property "a generated schedule body is a clean 4xx or a create, never a 500", ctx do
    check all(attrs <- attributes(), max_runs: 300) do
      body = %{data: %{type: "schedule", attributes: attrs}}
      status = post_schedule(ctx.conn, ctx.id, body)
      assert status < 500, "body #{inspect(attrs)} gave #{status}"
    end
  end

  property "a malformed envelope is refused, never a 500", ctx do
    check all(
            body <-
              one_of([
                json_scalar(),
                map_of(string(:printable, max_length: 10), json_scalar(), max_length: 4),
                constant(%{"data" => "not-an-object"}),
                constant(%{"data" => %{"attributes" => []}})
              ]),
            max_runs: 200
          ) do
      assert post_schedule(ctx.conn, ctx.id, body) < 500
    end
  end

  property "an over-long cron is always refused, never a 500", ctx do
    check all(filler <- string(:alphanumeric, min_length: 101, max_length: 2_000)) do
      body = %{data: %{type: "schedule", attributes: %{cron: "0 9 1 1 " <> filler}}}
      status = post_schedule(ctx.conn, ctx.id, body)
      assert status in 400..422, "over-long cron gave #{status}"
    end
  end

  property "generated query strings on the list never 500", ctx do
    key =
      one_of([
        string(:alphanumeric, max_length: 8),
        member_of(~w(filter sort include fields page[limit] page[offset]))
      ])

    val =
      one_of([
        string(:printable, max_length: 40),
        map(integer(), &to_string/1),
        constant("account")
      ])

    check all(params <- map_of(key, val, max_length: 5), max_runs: 300) do
      query = URI.encode_query(params)

      status =
        ctx.conn
        |> dispatch(@endpoint, :get, "/api/instances?" <> query)
        |> Map.fetch!(:status)

      assert status < 500, "query #{query} gave #{status}"
    end
  end
end
