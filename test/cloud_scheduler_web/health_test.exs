defmodule CloudSchedulerWeb.HealthTest do
  use CloudSchedulerWeb.ConnCase

  @moduletag :capture_log

  defp from(conn, address) do
    Plug.Test.put_peer_data(conn, %{address: address, port: 40_000, ssl_cert: nil})
  end

  test "S84 health: the machine itself gets the version, with no sign-in", %{conn: conn} do
    conn = get(conn, "/health")
    assert text_response(conn, 200) == "ok #{Application.spec(:cloud_scheduler, :vsn)}\n"
    assert get_resp_header(conn, "cache-control") == ["no-store"]
    assert CloudScheduler.Accounts.User |> Ash.read!() == []
  end

  test "S84 health: also while a test copy lets nobody sign in", %{conn: conn} do
    put_setting(:test_users, ["sam@example.com"])
    assert conn |> get("/health") |> response(200)
  end

  test "S84 health: an address of the machine other than 127.0.0.1", %{conn: conn} do
    sock = %{address: {192, 0, 2, 10}, port: 4000}
    conn = conn |> from({192, 0, 2, 10}) |> Plug.Test.put_sock_data(sock)
    assert conn |> get("/health") |> response(200)
  end

  test "S84 health: nobody else gets it", %{conn: conn} do
    # Another machine, and someone who isn't signed in at the proxy or is.
    assert conn |> from({192, 0, 2, 9}) |> get("/health") |> response(403)

    assert conn
           |> put_req_header("x-forwarded-for", "192.0.2.9")
           |> get("/health")
           |> response(401)

    assert conn |> signed_in() |> get("/health") |> response(404)
  end

  test "S84 health: a database that can't be read", %{conn: conn} do
    CloudScheduler.Repo.query!("ALTER TABLE cloud_accounts RENAME TO gone")
    conn = get(conn, "/health")
    assert response(conn, 503) == "The database can't be read. The log says why.\n"
  end
end
