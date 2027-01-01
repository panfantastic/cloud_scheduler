defmodule CloudSchedulerWeb.AdminNetworksTest.DevEndpoint do
  use Plug.Router
  use Plug.Debugger

  plug :match
  plug :dispatch

  get "/", do: raise("secret #{conn.host}")

  @before_compile CloudSchedulerWeb.Gate
end

defmodule CloudSchedulerWeb.AdminNetworksTest do
  use CloudSchedulerWeb.ConnCase

  import Phoenix.LiveViewTest

  alias __MODULE__.DevEndpoint
  alias CloudScheduler.{Accounts, FakeNotifier, Scheduling, Tick}

  @moduletag :capture_log

  setup do
    put_setting(:account_admin_emails, [])
    put_setting(:api_local_addr_ranges, ["10.1.0.0/16", "2001:db8:1::/48"])
    account(specific_slack_channel: "ops")
    at("15:00")
    cloud_instance("i-1")
    Tick.start()
  end

  # A connection from this address, as a browser would make it.
  defp from(conn, address, host \\ "10.1.0.9") do
    {:ok, ip} = address |> String.to_charlist() |> :inet.parse_address()

    Plug.Test.put_peer_data(%{conn | host: host, port: 4000}, %{
      address: ip,
      port: 5,
      ssl_cert: nil
    })
  end

  defp header(conn, name, value), do: put_req_header(conn, name, value)
  defp api(conn), do: header(conn, "accept", "application/vnd.api+json")

  test "S39 admin network: every page and the API, accounts included", %{conn: conn} do
    for address <- ["10.1.2.3", "10.1.255.255", "2001:db8:1::5", "::ffff:10.1.2.3"] do
      conn = from(conn, address)
      assert conn |> get("/") |> html_response(200) =~ "Provider accounts"
      assert conn |> get("/accounts") |> html_response(200) =~ "Main"
      assert {:ok, view, _html} = live(conn, "/accounts")
      assert render(view) =~ "direct-admin@"
      assert conn |> api() |> get("/api/instances") |> response(200)
    end

    emails = Enum.map(Accounts.list_users!(), & &1.email)

    assert Enum.sort(emails) ==
             ~w(direct-admin@10.1.2.3 direct-admin@10.1.255.255 direct-admin@2001:db8:1::5)
  end

  test "S39 admin network: what they do has their address, and the channel is warned", ctx do
    conn = ctx.conn |> from("10.1.2.3") |> api()
    body = Jason.encode!(%{data: %{attributes: %{minutes: 60}}})

    assert conn
           |> header("content-type", "application/vnd.api+json")
           |> post("/api/instances/#{seen("i-1").id}/start", body)
           |> response(201)

    assert [%{last_touched_by: %{email: "direct-admin@10.1.2.3"}} = run] = runs("i-1")
    assert [%{requested_by: %{email: "direct-admin@10.1.2.3"}}] = run.power_actions
    tick_until("15:46")
    assert [%{target: {:channel, "ops"}}] = FakeNotifier.attempts()
    assert Scheduling.get_open_run!(seen("i-1").id).warn_error == nil
  end

  test "S63 own Slack details: nobody's own when connected straight from a network", ctx do
    {:ok, view, html} = ctx.conn |> from("10.1.2.3") |> live("/me")
    assert html =~ "Sign in to set up your account."
    refute has_element?(view, "#contact")
    render_click(view, "connect")
    render_click(view, "save")
    assert FakeNotifier.attempts() == []
    assert [%{slack_contact: nil, slack_checked_at: nil}] = Accounts.list_users!()
  end

  test "S40 other networks: refused, whatever they send", %{conn: conn} do
    for address <- ["10.2.0.1", "192.0.2.1", "2001:db8:2::1", "::ffff:10.2.0.1"],
        path <- [
          "/",
          "/accounts",
          "/api/instances",
          "/no-such-page",
          "/favicon.ico",
          "/live/websocket",
          "/live/longpoll"
        ],
        headers <- [
          [],
          [{"x-forwarded-email", "sam@example.com"}],
          [{"x-forwarded-for", "10.1.2.3"}]
        ] do
      conn =
        Enum.reduce(headers, from(conn, address), fn {name, value}, conn ->
          header(conn, name, value)
        end)

      conn = get(conn, path)
      assert {address, path, conn.status} == {address, path, 403}
      assert conn.resp_body =~ String.replace(address, "::ffff:", "")
    end

    assert Accounts.list_users!() == []
  end

  test "S40 other networks: development's error page and its actions are behind the check" do
    for {method, path} <- [get: "/", post: "/__plug__/debugger/action"] do
      conn = method |> Plug.Test.conn(path) |> from("192.0.2.1") |> DevEndpoint.call([])
      assert conn.status == 403
      refute conn.resp_body =~ "secret"
    end
  end

  test "S40 other networks: the log says which address the app saw", %{conn: conn} do
    log = ExUnit.CaptureLog.capture_log(fn -> conn |> from("192.0.2.1") |> get("/") end)
    assert log =~ "192.0.2.1"
  end

  test "S40 other networks: a live connection is refused too", %{conn: conn} do
    page = conn |> from("10.1.2.3") |> get("/")
    assert html_response(page, 200)
    assert {:error, {:redirect, %{to: "/"}}} = page |> from("192.0.2.1") |> live()
    put_setting(:api_local_addr_ranges, [])
    assert {:error, {:redirect, %{to: "/"}}} = live(page)
  end

  test "S40 other networks: with no networks listed, only the proxy gets in", %{conn: conn} do
    put_setting(:api_local_addr_ranges, [])
    assert conn |> from("10.1.2.3") |> get("/") |> response(403)
    assert conn |> signed_in() |> get("/") |> html_response(200)
  end

  test "S41 behind a proxy: the header counts, and the proxy's network doesn't", %{conn: conn} do
    put_setting(:trusted_proxies, ["10.1.0.1"])
    proxied = from(conn, "10.1.0.1", "scheduler.example.com")

    assert proxied |> signed_in() |> get("/") |> html_response(200) =~ "sam@example.com"
    assert_error_sent 403, fn -> proxied |> signed_in() |> get("/accounts") end
    assert proxied |> get("/") |> response(401)
    # Nobody can pass themselves off as a direct admin.
    assert proxied |> signed_in("direct-admin@10.1.2.3") |> get("/") |> response(401)
    # This machine isn't in the list now.
    assert conn |> signed_in() |> get("/") |> response(403)
  end

  test "S41 behind a proxy: one that isn't trusted makes nobody an admin", %{conn: conn} do
    for {name, value} <- [
          {"x-forwarded-email", "sam@example.com"},
          {"x-forwarded-for", "10.1.2.3"},
          {"x-real-ip", "10.1.2.3"},
          {"forwarded", "for=10.1.2.3"},
          {"via", "1.1 proxy"}
        ] do
      body = conn |> from("10.1.0.1") |> header(name, value) |> get("/") |> response(403)
      assert body =~ "TRUSTED_PROXIES"
    end

    page = conn |> from("10.1.0.1") |> get("/")

    assert {:error, {:redirect, _}} =
             live(%{page | req_headers: [{"x-forwarded-for", "10.9.9.9"}]})
  end

  test "the development email is only for this machine", %{conn: conn} do
    put_setting(:dev_user_email, "dev@localhost")
    assert conn |> get("/") |> html_response(200) =~ "dev@localhost"
    assert conn |> from("192.0.2.1") |> get("/") |> response(403)
    assert conn |> from("10.1.2.3") |> get("/") |> html_response(200) =~ "direct-admin@10.1.2.3"
  end

  test "S42 other websites: a hostile name for the app is refused", %{conn: conn} do
    for host <- ["evil.example.com", "10.1.0.9.evil.com", "localhost.evil.com"],
        do: assert(conn |> from("10.1.2.3", host) |> get("/") |> response(403) =~ "address")

    for host <- ["10.1.0.9", "[2001:db8:1::9]", "2001:db8:1::9", "myserver", "localhost"],
        do: assert(conn |> from("10.1.2.3", host) |> get("/") |> html_response(200))
  end

  test "S42 other websites: a change that another website sends is refused", %{conn: conn} do
    id = seen("i-1").id
    conn = conn |> from("10.1.2.3") |> api()

    for origin <- ["https://evil.example.com", "http://10.1.0.9:81", "null"] do
      refused = conn |> header("origin", origin) |> post("/api/instances/#{id}/start")
      assert {origin, refused.status} == {origin, 403}
    end

    assert runs("i-1") == []

    refute (conn
            |> header("origin", "http://10.1.0.9:4000")
            |> post("/api/instances/#{id}/start")).status == 403
  end

  test "S42 other websites: a live connection from another website is refused", %{conn: conn} do
    direct = from(conn, "10.1.2.3")
    proxied = signed_in(conn)

    for path <- ["/live/websocket", "/live/longpoll", "/api/instances"] do
      for conn <- [direct, proxied],
          origin <- ["http://203.0.113.5", "http://203.0.113.5:4000", "http://other:4000", "null"] do
        body = conn |> header("origin", origin) |> get(path) |> response(403)
        assert body =~ "Another website"
      end

      for {conn, origin} <- [
            {direct, "http://10.1.0.9:4000"},
            {proxied, "http://localhost:4000"},
            {proxied, "http://127.0.0.1:4000"}
          ] do
        refute (conn |> header("origin", origin) |> get(path)).status == 403
      end
    end
  end
end
