defmodule CloudSchedulerWeb.Browser.HomeTest do
  use CloudSchedulerWeb.BrowserCase

  test "the home page opens, connects and shows who is signed in", %{conn: conn} do
    conn
    |> visit(~p"/")
    |> assert_has("[data-phx-main].phx-connected")
    |> assert_has("h1", text: "Instances")
    |> assert_has("p", text: "No accounts yet")
    |> assert_has("#current-user", text: "sam@example.com")
    |> screenshot("home.png")
  end
end
