defmodule CloudSchedulerWeb.Browser.ZoneFieldTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Scheduling, Settings, Tick}

  @moduletag :capture_log
  @moduletag browser_context_opts: [
               timezone_id: "Europe/London",
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  setup do
    account(regions: ["eu-west-2"])
    at("15:00")
    cloud_instance("i-1", region: "eu-west-2")
    Tick.start()
  end

  defp editor(conn) do
    conn
    |> visit("/?manage=#{seen("i-1").id}&schedule=new")
    |> assert_has("[data-phx-main].phx-connected")
    |> assert_has("#editor-heading:focus")
  end

  defp js(conn, script) do
    test = self()
    evaluate(conn, script, &send(test, {:js, &1}))
    assert_receive {:js, answer}
    answer
  end

  defp shown(conn, id) do
    js(conn, """
    [...document.querySelectorAll("##{id}-list [role=option]")]
      .filter(el => el.checkVisibility()).map(el => el.textContent.trim())
    """)
  end

  test "S68 finding a time zone: typing narrows the list, and Enter chooses", %{conn: conn} do
    boxes =
      "[...document.querySelectorAll('#schedules-modal :is(input, button)')]
        .filter(el => el.checkVisibility() && !el.closest('[popover]'))
        .map(el => el.getBoundingClientRect()).map(r => [r.x, r.y, r.width, r.height].map(Math.round))"

    conn = editor(conn)
    before = js(conn, boxes)

    conn =
      conn
      |> click("#timezone")
      |> assert_has("#timezone[aria-expanded=true]")
      |> assert_has("#timezone-list [aria-selected=true]", text: "Europe/London")

    assert length(shown(conn, "timezone")) > 300
    assert js(conn, boxes) == before

    conn =
      conn
      |> type("#timezone", "SYD")
      |> assert_has("#timezone-list [data-active]", text: "Australia/Sydney")

    assert shown(conn, "timezone") == ["Australia/Sydney"]

    conn =
      conn
      |> screenshot("s68_sydney.png")
      |> press("#timezone", "Enter")
      |> assert_has("#timezone[aria-expanded=false]")
      |> assert_has("#timezone", value: "Australia/Sydney")
      |> assert_has("#schedule-sentence", text: "09:00 to 12:00")

    assert js(conn, boxes) == before

    conn
    |> click_button("Add schedule")
    |> assert_has("#schedules", text: "Australia/Sydney")

    assert [%{timezone: "Australia/Sydney"}] = Scheduling.list_schedules!(seen("i-1").id)
  end

  test "S68 finding a time zone: spaces and parts of names, and the arrow keys", %{conn: conn} do
    conn = conn |> editor() |> click("#timezone") |> type("#timezone", "new york")
    assert_has(conn, "#timezone-list [data-active]", text: "America/New_York")
    assert shown(conn, "timezone") == ["America/New_York"]

    # What begins with the text comes first.
    conn =
      conn |> evaluate("document.querySelector('#timezone').select()") |> type("#timezone", "lon")

    assert_has(conn, "#timezone-list [data-active]", text: "Europe/London")
    assert ["Europe/London", second | _] = shown(conn, "timezone")

    conn
    |> press("#timezone", "ArrowDown")
    |> assert_has("#timezone-list [data-active]", text: second)
    |> press("#timezone", "ArrowUp")
    |> press("#timezone", "ArrowDown")
    |> press("#timezone", "Enter")
    |> assert_has("#timezone", value: second)
  end

  test "S68 finding a time zone: only a real one can be chosen", %{conn: conn} do
    conn
    |> editor()
    |> click("#timezone")
    |> type("#timezone", "narnia")
    |> assert_has("#timezone-list", text: "No time zone has “narnia” in its name.")
    |> screenshot("s68_none.png")
    |> press("#timezone", "Enter")
    # Escape closes the list alone, and puts back what was chosen.
    |> press("#timezone", "Escape")
    |> assert_has("#timezone", value: "Europe/London")
    |> assert_has("#editor-heading")
    |> click("#timezone")
    |> type("#timezone", "syd")
    |> click("#editor-heading")
    |> assert_has("#timezone[aria-expanded=false]")
    |> assert_has("#timezone", value: "Europe/London")
    |> click_button("Add schedule")
    |> assert_has("#schedules", text: "Europe/London")
  end

  test "S68 finding a time zone: a whole name typed counts when leaving the box", %{conn: conn} do
    conn
    |> editor()
    |> click("#timezone")
    |> type("#timezone", "asia/tokyo")
    |> click("#editor-heading")
    |> assert_has("#timezone[aria-expanded=false]")
    |> assert_has("#timezone", value: "Asia/Tokyo")
    |> click("#timezone")
    |> type("#timezone", "europe/oslo")
    |> press("#timezone", "Escape")
    |> assert_has("#timezone", value: "Asia/Tokyo")
    |> click_button("Add schedule")
    |> assert_has("#schedules", text: "Asia/Tokyo")
  end

  @tag browser_context_opts: [
         timezone_id: "Europe/London",
         viewport: %{width: 1280, height: 560},
         extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
       ]
  test "S68 finding a time zone: the end of the list can be reached in a low window", ctx do
    conn = ctx.conn |> editor() |> click("#timezone")
    conn = evaluate(conn, "document.querySelector('#timezone-list').scrollTop = 1e6")
    Process.sleep(200)

    assert js(conn, """
           (() => {
             const list = document.querySelector("#timezone-list")
             const [box, last] = [list, list.querySelector("[role=option]:last-child")]
               .map(el => el.getBoundingClientRect())
             return [box.height < 320, last.bottom <= box.bottom + 1, box.bottom <= innerHeight]
           })()
           """) == [true, true, true]
  end

  test "S68 finding a time zone: in the settings too, with the mouse", %{conn: conn} do
    # So that what is saved here is put back afterwards.
    put_setting(:default_timezone, "Europe/London")

    conn
    |> visit("/settings")
    |> assert_has("[data-phx-main].phx-connected")
    |> click("#default_timezone")
    |> type("#default_timezone", "tok")
    |> assert_has("#default_timezone-list [data-active]", text: "Asia/Tokyo")
    |> click("#default_timezone-list [role=option][data-active]")
    |> assert_has("#default_timezone", value: "Asia/Tokyo")
    |> screenshot("s68_settings.png")
    |> click_button("Save settings")
    |> assert_has("#changes", text: "to Asia/Tokyo")

    assert Settings.default_timezone() == "Asia/Tokyo"
  end
end
