defmodule CloudSchedulerWeb.Browser.TimePickerTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.Tick

  @moduletag :capture_log
  @moduletag browser_context_opts: [
               timezone_id: "Europe/London",
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  @hour "#until-time-picker [data-part=hour]"
  @minute "#until-time-picker [data-part=minute]"

  setup do
    account()
    at("15:00")
    cloud_instance("i-1", state: :running)
    Tick.start()
    {:ok, before: open_run("i-1").stop_at}
  end

  defp panel(conn, path \\ "/?manage=") do
    conn
    |> visit("#{path}#{seen("i-1").id}")
    |> assert_has("[data-phx-main].phx-connected")
    |> assert_has("#until-time")
  end

  defp typed(conn, text) do
    conn |> fill_in("#until-time", "Time", with: text) |> assert_has("#choice-until:checked")
  end

  defp picking(conn) do
    conn
    |> evaluate("document.querySelector('#until-time-open').scrollIntoView({block: 'center'})")
    |> evaluate("document.querySelector('#until-time-open').click()")
    |> assert_has("#{@hour}:focus")
  end

  defp js(conn, script) do
    test = self()
    evaluate(conn, script, &send(test, {:js, &1}))
    assert_receive {:js, answer}
    answer
  end

  defp shown(conn, column),
    do:
      js(conn, "[...document.querySelectorAll('#{column} [data-row]')].map(el => el.textContent)")

  defp wheel(conn, column, delta) do
    evaluate(
      conn,
      """
      document.querySelector("#{column}")
        .dispatchEvent(new WheelEvent("wheel", {deltaY: #{delta}, cancelable: true, bubbles: true}))
      """
    )
  end

  # From just above the lower edge of one of the five values, by so many pixels.
  defp drag(conn, column, row, by) do
    evaluate(
      conn,
      """
      const column = document.querySelector("#{column}")
      column.setPointerCapture = () => {}
      const y = column.querySelectorAll("[data-row]")[#{row}].getBoundingClientRect().bottom - 4
      const send = (type, clientY) =>
        column.dispatchEvent(new PointerEvent(type, {clientY, button: 0, pointerId: 1, bubbles: true}))
      send("pointerdown", y)
      if (#{by}) send("pointermove", y + #{by})
      send("pointerup", y + #{by})
      """
    )
  end

  test "S66 time picker: wheel, drag, click and arrows, over the page", ctx do
    conn = ctx.conn |> panel() |> typed("18:07")

    boxes =
      "[...document.querySelectorAll('#manage input, #manage button')]
      .filter(el => el.checkVisibility() && !el.closest('[popover]'))
      .map(el => el.getBoundingClientRect()).map(r => [r.x + scrollX, r.y + scrollY].map(Math.round))"

    conn = picking(conn)
    assert_has(conn, "#until-time-picker:popover-open")
    conn = conn |> press(@hour, "Escape") |> refute_has("#until-time-picker:popover-open")
    before = js(conn, boxes)
    conn = picking(conn)

    assert shown(conn, @hour) == ~w(16 17 18 19 20)
    assert shown(conn, @minute) == ~w(05 06 07 08 09)
    assert js(conn, boxes) == before

    conn = conn |> wheel(@hour, 120) |> assert_has("#until-time", value: "19:07")
    # A touchpad sends small ones, which add up.
    conn = conn |> wheel(@hour, -20) |> wheel(@hour, -20)
    conn = assert_has(conn, "#until-time", value: "18:07")

    # Less than a row is neither a click nor a step.
    conn = drag(conn, @minute, 2, 30)
    assert shown(conn, @minute) == ~w(05 06 07 08 09)
    conn = conn |> drag(@minute, 2, -95) |> assert_has("#until-time", value: "18:09")
    conn = conn |> drag(@minute, 0, 0) |> assert_has("#until-time", value: "18:07")
    conn = conn |> drag(@minute, 3, 0) |> assert_has("#until-time", value: "18:08")
    conn = conn |> drag(@minute, 3, 0) |> assert_has("#until-time", value: "18:09")

    conn
    |> press(@hour, "ArrowUp")
    |> assert_has("#until-time", value: "17:09")
    |> assert_has("#sentence", text: "17:09")
    |> assert_has("#{@hour}[aria-valuetext='17']")
    |> screenshot("s66_panel.png")
    |> press(@hour, "Enter")
    |> refute_has("#until-time-picker:popover-open")
    |> assert_has("#until-time-open:focus")

    assert js(conn, boxes) == before
    assert open_run("i-1").stop_at == ctx.before
  end

  test "S66 time picker: the columns go round, each by itself", %{conn: conn} do
    conn
    |> panel()
    |> typed("23:59")
    |> tap(fn conn ->
      conn |> picking()
      assert shown(conn, @hour) == ~w(21 22 23 00 01)
    end)
    |> press(@minute, "ArrowDown")
    |> assert_has("#until-time", value: "23:00")
    |> press(@hour, "ArrowDown")
    |> assert_has("#until-time", value: "00:00")
    |> press(@minute, "ArrowUp")
    |> assert_has("#until-time", value: "00:59")
  end

  test "S66 time picker: many quick steps all arrive", %{conn: conn} do
    conn = conn |> panel() |> typed("20:00") |> picking()

    conn
    |> evaluate("""
    for (let i = 0; i < 25; i++) document.querySelector("#{@minute}")
      .dispatchEvent(new WheelEvent("wheel", {deltaY: 120, cancelable: true}))
    """)
    |> assert_has("#sentence", text: "20:25")
    |> assert_has("#until-time", value: "20:25")
  end

  test "S66 time picker: typing still works, and a mistake starts the columns at 12:00",
       %{conn: conn} do
    conn =
      conn
      |> panel()
      |> typed("9:05")
      |> assert_has("#sentence", text: "passed")
      |> typed("6 PM")
      |> assert_has("#manage", text: "24-hour clock")
      |> picking()

    assert shown(conn, @hour) == ~w(10 11 12 13 14)

    # Opening it changes nothing. The chosen value can be clicked as well.
    conn
    |> assert_has("#until-time", value: "6 PM")
    |> drag(@hour, 2, 0)
    |> assert_has("#until-time", value: "12:00")
    |> click_button("Done")
    |> assert_has("#until-time-open:focus")
  end

  test "S66 time picker: beside the box when neither above nor below has room", %{conn: conn} do
    conn = conn |> panel() |> picking()

    assert js(conn, """
           const a = document.querySelector("#until-time-picker").getBoundingClientRect()
           const b = document.querySelector("#until-time-field").getBoundingClientRect();
           (a.right <= b.left || a.left >= b.right || a.bottom <= b.top || a.top >= b.bottom) && a.top >= 0
           """)
  end

  @tag browser_context_opts: [
         viewport: %{width: 390, height: 700},
         timezone_id: "Europe/London",
         extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
       ]
  test "S66 time picker: fits a phone, above the box without room below", %{conn: conn} do
    conn = conn |> panel("/instances/") |> typed("18:00")

    for block <- ~w(start end center) do
      evaluate(
        conn,
        "document.querySelector('#until-time-open').scrollIntoView({block: '#{block}'})"
      )

      conn
      |> evaluate("document.querySelector('#until-time-open').click()")
      |> assert_has("#{@hour}:focus")
      |> screenshot("s66_phone_#{block}.png")

      [above?, below?, inside?] =
        js(conn, """
        const p = document.querySelector("#until-time-picker").getBoundingClientRect()
        const box = document.querySelector("#until-time").getBoundingClientRect();
        [p.bottom <= box.top, p.top >= box.bottom, p.top >= 0 && p.left >= 0 && p.right <= innerWidth && p.bottom <= innerHeight]
        """)

      assert inside?
      assert above? or below?
      if block != "center", do: assert(above? == (block == "end"))
      conn |> press(@hour, "Escape") |> refute_has("#until-time-picker:popover-open")
    end
  end
end
