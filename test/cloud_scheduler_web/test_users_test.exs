defmodule CloudSchedulerWeb.TestUsersTest do
  use CloudSchedulerWeb.ConnCase

  import Phoenix.LiveViewTest

  alias CloudScheduler.{Accounts, Tick}

  @moduletag :capture_log

  setup do
    put_setting(:account_admin_emails, [])
    put_setting(:api_local_addr_ranges, ["10.1.0.0/16"])
    put_setting(:test_users, ["ann@example.com", "bob@example.com"])
    account()
    at("15:00")
    cloud_instance("i-1")
    Tick.start()
  end

  defp from(conn, address) do
    {:ok, ip} = address |> String.to_charlist() |> :inet.parse_address()

    Plug.Test.put_peer_data(%{conn | host: "10.1.0.9", port: 4000}, %{
      address: ip,
      port: 5,
      ssl_cert: nil
    })
  end

  defp direct(conn), do: from(conn, "10.1.2.3")

  # The next request of the same browser.
  defp again(conn), do: conn |> recycle() |> direct()

  defp switch(conn, email), do: conn |> direct() |> post("/test-user", %{"email" => email})

  defp who(html),
    do: html |> LazyHTML.from_document() |> LazyHTML.query("#current-user") |> LazyHTML.text()

  test "S69 test users: off unless the setting names some", %{conn: conn} do
    acting = switch(conn, "ann@example.com")
    assert acting |> again() |> get("/") |> html_response(200) |> who() == "ann@example.com"

    put_setting(:test_users, [])
    html = acting |> again() |> get("/") |> html_response(200)
    assert who(html) == "direct-admin@10.1.2.3"
    refute html =~ "test-users"
    assert conn |> switch("ann@example.com") |> response(404)
    {:ok, view, _html} = acting |> again() |> live("/")
    assert view |> render() |> who() == "direct-admin@10.1.2.3"
  end

  test "S69 test users: pages, live connections and the API all act as the one chosen", ctx do
    conn = switch(ctx.conn, "ann@example.com")
    assert redirected_to(conn) == "/"

    {:ok, view, html} = conn |> again() |> live("/")
    assert who(html) == "ann@example.com"
    assert view |> render() |> who() == "ann@example.com"
    assert has_element?(view, "#test-users", "You are acting as ann@example.com")

    body = Jason.encode!(%{data: %{attributes: %{minutes: 60}}})

    assert conn
           |> again()
           |> put_req_header("accept", "application/vnd.api+json")
           |> put_req_header("content-type", "application/vnd.api+json")
           |> post("/api/instances/#{seen("i-1").id}/start", body)
           |> response(201)

    assert [%{last_touched_by: %{email: "ann@example.com"}}] = runs("i-1")

    back = conn |> again() |> post("/test-user", %{"email" => ""})
    assert back |> again() |> get("/") |> html_response(200) |> who() == "direct-admin@10.1.2.3"
  end

  test "S69 test users: aren't admins, unless ACCOUNT_ADMIN_EMAILS has them", %{conn: conn} do
    conn = switch(conn, "ann@example.com")
    assert_error_sent 403, fn -> conn |> again() |> get("/accounts") end
    refute conn |> again() |> get("/") |> html_response(200) =~ ~s(href="/accounts")

    put_setting(:account_admin_emails, ["ann@example.com"])
    assert conn |> again() |> get("/accounts") |> html_response(200) =~ "ann@example.com"
  end

  test "S69 test users: the page that says no has the strip too", %{conn: conn} do
    conn = switch(conn, "ann@example.com")
    {403, _headers, html} = assert_error_sent 403, fn -> conn |> again() |> get("/accounts") end
    assert html =~ "You are acting as"

    put_setting(:test_users, [])

    {403, _headers, html} =
      assert_error_sent 403, fn ->
        conn
        |> recycle()
        |> from("127.0.0.1")
        |> put_req_header("x-forwarded-email", "sam@example.com")
        |> get("/accounts")
      end

    refute html =~ "test-users"
  end

  test "S69 test users: capitals in the setting make no difference", %{conn: conn} do
    put_setting(:test_users, ["Ann@Example.com"])
    conn = switch(conn, "ann@example.com")
    html = conn |> again() |> get("/") |> html_response(200)
    assert who(html) == "ann@example.com"

    pressed =
      html |> LazyHTML.from_document() |> LazyHTML.query("#test-users [aria-pressed=true]")

    assert pressed |> LazyHTML.text() |> String.trim() == "ann@example.com"
  end

  test "S69 test users: nobody can become anyone else", %{conn: conn} do
    for email <- ["sam@example.com", "direct-admin@10.1.9.9", "ann@example.com "] do
      conn = switch(conn, email)
      assert conn.status == 404
      assert conn |> again() |> get("/") |> html_response(200) |> who() == "direct-admin@10.1.2.3"
    end

    assert conn |> direct() |> post("/test-user", %{}) |> response(404)

    # A link can't do it, and neither can another website.
    assert conn |> direct() |> get("/test-user?email=ann@example.com") |> response(404)

    assert conn
           |> put_req_header("origin", "https://evil.example")
           |> switch("ann@example.com")
           |> response(403)

    assert_error_sent 403, fn ->
      conn
      |> Map.update!(:private, &Map.delete(&1, :plug_skip_csrf_protection))
      |> switch("ann@example.com")
    end

    refute Enum.any?(Accounts.list_users!(), &(to_string(&1.email) =~ "ann"))
  end

  test "S69 test users: nobody can sign in through the proxy meanwhile", %{conn: conn} do
    for path <- ["/", "/api/instances", "/test-user", "/live/websocket"] do
      conn =
        conn
        |> from("127.0.0.1")
        |> put_req_header("x-forwarded-email", "sam@example.com")
        |> get(path)

      assert {path, conn.status} == {path, 403}
      assert conn.resp_body =~ "TEST_USERS"
    end

    # The setting lets nobody in who couldn't come in before.
    assert conn
           |> from("192.0.2.1")
           |> post("/test-user", %{"email" => "ann@example.com"})
           |> response(403)

    assert Accounts.list_users!() == []
  end

  test "S69 test users: the strip is on every page", %{conn: conn} do
    account = hd(CloudScheduler.Inventory.list_accounts!())
    put_setting(:account_admin_emails, ["ann@example.com"])
    conn = switch(conn, "ann@example.com")

    for path <- [
          "/",
          "/instances/#{seen("i-1").id}",
          "/accounts",
          "/accounts/new",
          "/accounts/#{account.id}/events",
          "/settings",
          "/me"
        ] do
      assert {path, true} ==
               {path, conn |> again() |> get(path) |> html_response(200) =~ "You are acting as"}
    end
  end
end
