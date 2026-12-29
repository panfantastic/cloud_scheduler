defmodule CloudSchedulerWeb.Browser.AdminNetworksTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.Tick

  # No email header: this browser comes straight to the app.
  @moduletag browser_context_opts: [timezone_id: "Europe/London"]

  test "S39 admin network: a browser starts an instance and opens the accounts", %{conn: conn} do
    put_setting(:account_admin_emails, [])
    put_setting(:trusted_proxies, [])
    put_setting(:api_local_addr_ranges, ["127.0.0.1/32"])
    account()
    at("15:00")
    cloud_instance("i-1")
    Tick.start()

    conn
    # By address, as people on such a network open it
    |> visit("http://127.0.0.1:#{URI.parse(CloudSchedulerWeb.Endpoint.url()).port}/")
    |> assert_has("[data-phx-main].phx-connected")
    |> click_link("Manage i-1")
    |> within("#manage", &click_button(&1, "Turn on"))
    |> assert_has("[data-instance='i-1'] [data-role=state]", text: "Running")
    |> click_button("Back to the choices")
    |> click_link("History and tags")
    |> assert_has("#history", text: "direct-admin@127.0.0.1")
    |> screenshot("s39_history.png")
    |> click_link("Provider accounts")
    |> assert_has("h2", text: "Main")
    |> screenshot("s39_accounts.png")
  end
end
