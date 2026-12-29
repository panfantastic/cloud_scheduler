defmodule CloudSchedulerWeb.Browser.TestUsersTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Inventory, Tick}

  @moduletag :capture_log
  # No email header: this browser comes straight to the app.
  @moduletag browser_context_opts: [timezone_id: "Europe/London"]

  # Where each one is, for switching must not move them.
  defp buttons(conn) do
    test = self()

    script = """
    [...document.querySelectorAll("#test-users button")].map(el => el.getBoundingClientRect())
      .map(r => [r.x, r.y, r.width, r.height].map(Math.round))
    """

    evaluate(conn, script, &send(test, {:buttons, &1}))
    assert_receive {:buttons, [_yourself, _ann, _bob] = boxes}
    boxes
  end

  test "S69 test users: one locks an instance, and the other can't stop it", %{conn: conn} do
    put_setting(:account_admin_emails, [])
    put_setting(:trusted_proxies, [])
    put_setting(:api_local_addr_ranges, ["127.0.0.1/32"])
    put_setting(:test_users, ["ann@example.com", "bob@example.com"])
    account()
    at("15:00")
    cloud_instance("i-1")
    Tick.start()
    home = "http://127.0.0.1:#{URI.parse(CloudSchedulerWeb.Endpoint.url()).port}/"

    conn = visit(conn, home)
    before = buttons(conn)

    conn =
      conn
      |> assert_has("#test-users", text: "You are acting as yourself, an admin")
      |> assert_has("#test-users [aria-pressed=true]", text: "Yourself")
      |> within("#test-users", &click_button(&1, "ann@example.com"))
      |> assert_has("#test-users", text: "You are acting as ann@example.com")
      |> assert_has("#test-users [aria-pressed=true]", text: "ann@example.com")
      |> refute_has("a", text: "Provider accounts")

    conn
    |> assert_has("[data-phx-main].phx-connected")
    |> tap(&assert buttons(&1) == before)
    |> click_link("Manage i-1")
    |> within("#manage", &click_button(&1, "Turn on"))
    |> assert_has("[data-instance='i-1'] [data-role=state]", text: "Running")

    Inventory.lock_instance!(seen("i-1").id, actor: user("ann@example.com"))

    conn
    |> within("#test-users", &click_button(&1, "bob@example.com"))
    |> assert_has("#current-user", text: "bob@example.com")
    |> assert_has("[data-phx-main].phx-connected")
    |> click_link("Manage i-1")
    |> assert_has("#manage", text: "ann@example.com")
    |> assert_has("#manage button:disabled", text: "Stop now")
    |> screenshot("s69_bob.png")
    |> within("#test-users", &click_button(&1, "Yourself"))
    |> assert_has("#current-user", text: "direct-admin@127.0.0.1")
    |> assert_has("a", text: "Provider accounts")
    |> screenshot("s69_yourself.png")
  end
end
