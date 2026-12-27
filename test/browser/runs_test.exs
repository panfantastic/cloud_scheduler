defmodule CloudSchedulerWeb.Browser.RunsTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{FakeClock, FakeNotifier, FakeProvider, Scheduling, Tick}

  @moduletag :capture_log

  # The browser is in New York, five hours behind UTC, so 18:00 UTC shows as 13:00.
  @moduletag browser_context_opts: [
               timezone_id: "America/New_York",
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  @row ~s([data-instance="i-1"])
  @panel "#manage"

  setup do
    account()
    at("14:59")
    cloud_instance("i-1")
    Tick.start()
    at("15:00")
  end

  defp open(conn, path \\ "/") do
    conn |> visit(path) |> assert_has("[data-phx-main].phx-connected")
  end

  defp start(params \\ %{}), do: Scheduling.start_run!(seen("i-1").id, params, actor: user())

  # Opens the instance in the side panel.
  defp manage(conn) do
    conn |> open() |> click_link("Manage i-1") |> assert_has(@panel, text: "i-1")
  end

  defp in_panel(conn, fun), do: within(conn, @panel, fun)
  defp save(conn), do: in_panel(conn, &click_button(&1, "Save stop time"))
  defp choice(conn, label), do: in_panel(conn, &choose(&1, label, []))

  # Where each control is within the panel: its left and top edge, width and height.
  defp places(conn) do
    test = self()

    evaluate(
      conn,
      """
      const from = document.querySelector("#manage [data-controls]").getBoundingClientRect()
      Object.fromEntries([...document.querySelectorAll("#manage [id]")]
        .filter(el => el.matches("button, input, a") && !el.closest("dialog"))
        .map(el => [el.id, el.getBoundingClientRect()])
        .map(([id, r]) => [id, [r.x - from.x, r.y - from.y, r.width, r.height].map(Math.round)]))
      """,
      &send(test, {:places, &1})
    )

    assert_receive {:places, places}
    places
  end

  # Controls that are only there some of the time are compared when they are.
  defp assert_nothing_moved(conn, before) do
    now = places(conn)
    assert map_size(now) >= 8
    assert Map.take(now, Map.keys(before)) == Map.take(before, Map.keys(now))
    conn
  end

  test "S11 start and stop now: with the history naming the user", %{conn: conn} do
    conn
    |> manage()
    |> assert_has("#sentence", text: "It will stop today at 13:00.")
    |> assert_has("#save", text: "Turn on for 3 hours")
    |> screenshot("s11_stopped.png")
    |> in_panel(&click_button(&1, "Turn on"))
    |> assert_has("#{@row} [data-role=state]", text: "Running")
    |> assert_has("#{@row} [data-role=stop]", text: "Stops today at 13:00")
    |> screenshot("s11_started.png")
    |> in_panel(&click_button(&1, "Stop now"))
    |> assert_has("dialog[open]", text: "Stop i-1 now?")
    |> screenshot("s11_stop_asked.png")
    |> within("dialog[open]", &click_button(&1, "Stop i-1"))
    |> refute_has("dialog[open]")
    |> assert_has("#{@row} [data-role=state]", text: "Stopped")
    |> refute_has("#{@row} [data-role=stop]")
    |> assert_has("#stop-now[disabled]")
    |> click_link("History and tags")
    |> assert_has("#history", text: "Stopped by a user")
    |> assert_has("#history", text: "Start by sam@example.com")
    |> assert_has("#history", text: "Stop by sam@example.com")
    |> screenshot("s11_history.png")

    assert length(sent(:start)) == 1 and length(sent(:stop)) == 1
  end

  test "S33 no accidents: nothing changes until the second step", %{conn: conn} do
    start()
    before = open_run("i-1")

    conn =
      conn
      |> manage()
      |> in_panel(&click_button(&1, "More hours"))
      |> assert_has("#choice-hours:checked")
      |> assert_has("#sentence", text: "It will stop today at 15:00.")
      |> choice("Keep on")
      |> assert_has("#sentence", text: "It will stay on until someone stops it.")

    # The question opens over the page, and never under the pointer.
    conn
    |> in_panel(&click_button(&1, "Stop now"))
    |> assert_has("dialog[open]", text: "Stop i-1 now?")
    |> assert_has("dialog[open]", text: "Anyone using it will lose their connection.")
    |> assert_clear_of_stop_now()
    |> screenshot("s33_no_accidents.png")
    |> assert_has("dialog[open] button:focus", text: "Cancel")
    |> press("dialog[open]", "Escape")
    |> refute_has("dialog[open]")
    |> assert_has("#stop-now:focus")
    |> evaluate(~s|document.querySelector("#stop-now").click()|)
    |> click_mouse_where_stop_now_is()
    |> assert_has("dialog[open]")
    |> within("dialog[open]", &click_button(&1, "Cancel"))
    |> refute_has("dialog[open]")
    |> assert_has("#choice-keep:checked")
    |> manage()
    |> assert_has("#choice-until:checked")
    |> assert_has("#sentence", text: "It will stop today at 13:00. No change.")
    |> save()
    |> assert_has("#sentence", text: "Nothing was changed.")

    assert sent(:stop) == []
    assert open_run("i-1") == before
  end

  # Clicks whatever is on top there, like a hand that clicks twice.
  defp click_mouse_where_stop_now_is(conn) do
    evaluate(conn, """
    (() => {
      const r = document.querySelector("#stop-now").getBoundingClientRect()
      document.elementFromPoint(r.x + r.width / 2, r.y + r.height / 2)?.click()
    })()
    """)
  end

  defp assert_clear_of_stop_now(conn) do
    evaluate(
      conn,
      """
      (() => {
        const a = document.querySelector("#stop-now").getBoundingClientRect()
        const b = document.querySelector("dialog[open]").getBoundingClientRect()
        return b.width > 0 && (b.right <= a.left || b.left >= a.right || b.bottom <= a.top || b.top >= a.bottom)
      })()
      """,
      &assert(&1 == true)
    )
  end

  test "S33 no accidents: a refused save never becomes a start", %{conn: conn} do
    start()
    conn = conn |> manage() |> choice("Keep on")
    FakeProvider.change_instance("i-1", state: :stopped)
    event_arrives("i-1")

    conn
    |> assert_has("#sentence", text: "It isn't running any more.")
    |> save()
    |> assert_has("#save", text: "Turn on", exact: true)
    |> in_panel(&click_button(&1, "Turn on"))
    |> assert_has("#sentence", text: "Choose how long it stays on.")
    |> refute_has("#choices :checked")
    |> screenshot("s33_refused_save.png")

    assert length(sent(:start)) == 1
    assert open_run("i-1") == nil
  end

  test "S33 no accidents: Enter in a field starts nothing", %{conn: conn} do
    conn
    |> manage()
    |> in_panel(&fill_in(&1, "Time", with: "18:00"))
    |> press("#until-time", "Enter")
    |> choice("Keep on")
    |> assert_has("#save", text: "Turn on with no stop time")
    |> screenshot("s33_enter.png")

    assert sent(:start) == []
  end

  test "S35 nothing moves: it comes on while someone chooses", %{conn: conn} do
    conn = conn |> manage() |> choice("Keep on")
    start()

    conn
    |> assert_has("#sentence", text: "It has been turned on, and stops today at 13:00.")
    |> assert_has("#choice-keep:checked")
    |> screenshot("s35_came_on.png")
    |> in_panel(&click_button(&1, "Turn on"))
    |> assert_has("#sentence[role=alert]", text: "It has been turned on")
    |> assert_has("#save", text: "Save stop time")
    |> choice("Add hours")
    |> assert_has("#sentence", text: "It will stop today at 14:00.")

    assert open_run("i-1").stop_at == utc("18:00")
  end

  test "S35 nothing moves: the list keeps its place too", %{conn: conn} do
    schedule("i-1", cron: "0 9 * * 1-5", timezone: "America/New_York")
    cloud_instance("i-2")
    CloudScheduler.Inventory.Poller.poll_all()
    test = self()

    place = fn conn, name ->
      evaluate(
        conn,
        ~s|document.querySelector('[data-instance="i-2"]').getBoundingClientRect().y|,
        &send(test, {name, &1})
      )
    end

    conn = conn |> open() |> assert_has(@row, text: "Scheduled") |> place.(:before)
    Scheduling.start_run!(seen("i-1").id, %{stop_at: ~U[2026-01-14 17:00:00Z]}, actor: user())

    conn
    |> assert_has("#{@row} [data-role=stop]", text: "Stops on Wed 14 Jan at 12:00")
    |> place.(:after)
    |> screenshot("s35_list.png")

    assert_receive {:before, y}
    assert_receive {:after, ^y}
  end

  test "a slow answer keeps the user's next choice, and leaving doesn't lose the start", %{
    conn: conn
  } do
    FakeProvider.hold(:get_instance)

    conn =
      conn
      |> manage()
      |> in_panel(&click_button(&1, "Turn on"))
      |> assert_has("#sentence", text: "One moment.")
      |> choice("Keep on")
      |> assert_has("#choice-keep:checked")

    FakeProvider.release()

    conn =
      conn
      |> assert_has("#{@row} [data-role=stop]", text: "today at 13:00")
      |> assert_has("#save", text: "Save stop time")
      |> assert_has("#choice-keep:checked")
      |> screenshot("slow_answer.png")

    FakeProvider.change_instance("i-1", state: :stopped)
    event_arrives("i-1")
    FakeProvider.hold(:get_instance)

    conn =
      conn
      |> manage()
      |> in_panel(&click_button(&1, "Turn on"))
      |> assert_has("#sentence", text: "One moment.")
      |> click_link("History and tags")
      |> assert_has("#history")

    FakeProvider.release()
    assert_has(conn, "#manage [data-role=state]", text: "Running")
  end

  test "stopping outside the app disables the main button until it has stopped", %{conn: conn} do
    start()
    conn = manage(conn)
    FakeProvider.change_instance("i-1", state: :stopping)
    event_arrives("i-1")

    conn
    |> assert_has("#save[disabled]")
    |> assert_has("#sentence", text: "You can turn it on again when it has stopped.")
    |> screenshot("stopping_outside.png")
  end

  test "S35 nothing moves: whatever is chosen, asked or changed", %{conn: conn} do
    start()
    conn = manage(conn)
    before = places(conn)

    conn =
      conn
      |> in_panel(&click_button(&1, "More hours"))
      |> assert_has("#choice-hours:checked")
      |> assert_nothing_moved(before)
      |> in_panel(&fill_in(&1, "Day", with: "2026-01-04"))
      |> assert_has("#choice-until:checked")
      |> assert_has("#sentence", text: "That time has passed")
      |> assert_nothing_moved(before)
      |> choice("Keep on")
      |> assert_has("#sentence", text: "stay on")
      |> assert_nothing_moved(before)
      |> in_panel(&click_button(&1, "Stop now"))
      |> assert_has("dialog[open]")
      |> assert_nothing_moved(before)
      |> within("dialog[open]", &click_button(&1, "Cancel"))

    # Someone stops it in AWS while this user is choosing.
    FakeProvider.change_instance("i-1", state: :stopped)
    event_arrives("i-1")

    conn
    |> assert_has("#{@row} [data-role=state]", text: "Stopped")
    |> assert_has("#manage [data-role=state]", text: "Stopped")
    |> assert_has("#choice-keep:checked")
    |> assert_nothing_moved(before)
    |> screenshot("s35_nothing_moves.png")
    |> save()
    |> assert_has("#sentence[role=alert]", text: "isn't running")
    |> assert_has("#save", text: "Turn on")
    |> assert_nothing_moved(before)
  end

  test "S2 outside start: the 18:00 stop is shown", %{conn: conn} do
    conn = conn |> open() |> refute_has("#{@row} [data-role=stop]")
    FakeProvider.change_instance("i-1", state: :running)
    event_arrives("i-1")

    conn
    |> assert_has("#{@row} [data-role=stop]", text: "today at 13:00")
    |> screenshot("s2_outside_start.png")
  end

  test "S5 indefinite: the page shows ∞", %{conn: conn} do
    start()

    conn
    |> manage()
    |> choice("Keep on")
    |> save()
    |> assert_has("#{@row} [data-role=stop]", text: "∞ No stop time")
    |> assert_has("#sentence", text: "Saved.")
    |> assert_has("#choice-keep:checked")
    |> screenshot("s5_indefinite.png")

    assert open_run("i-1").stop_mode == :indefinite
  end

  test "hours are added to the current stop, or to now when there is none", %{conn: conn} do
    start()

    conn =
      conn
      |> manage()
      |> choice("Add hours")
      |> assert_has("#sentence", text: "It will stop today at 14:00.")
      |> save()
      |> assert_has("#{@row} [data-role=stop]", text: "today at 14:00")

    assert open_run("i-1").stop_at == utc("19:00")
    Scheduling.set_stop_time!(seen("i-1").id, %{stop_mode: :indefinite}, actor: user())

    conn
    |> assert_has("#choice-keep:checked")
    |> choice("Add hours")
    |> assert_has("#sentence", text: "It will stop today at 11:00.")
    |> save()
    |> assert_has("#{@row} [data-role=stop]", text: "today at 11:00")

    assert open_run("i-1").stop_at == utc("16:00")
  end

  test "S33 no accidents: a double click on the main button adds the hours once", %{conn: conn} do
    start()

    conn =
      conn
      |> manage()
      |> choice("Add hours")
      |> assert_has("#sentence", text: "It will stop today at 14:00.")
      |> evaluate(
        ~s|document.querySelector("#save").click(); document.querySelector("#save").click()|
      )
      |> assert_has("#{@row} [data-role=stop]", text: "today at 14:00")
      |> assert_has("#sentence", text: "Saved. It will stop today at 14:00.")
      |> assert_has("#choice-until:checked")
      |> choice("Keep on")
      |> choice("Until a time")
      |> save()
      |> assert_has("#sentence", text: "Nothing was changed.")

    screenshot(conn, "s33_double_click.png")
    assert open_run("i-1").stop_at == utc("19:00")
    assert [_only_one] = Enum.filter(open_run("i-1").power_actions, &(&1.action == :adjust))
  end

  test "the main button says what it does", %{conn: conn} do
    conn
    |> manage()
    |> choice("Keep on")
    |> assert_has("#save", text: "Turn on with no stop time")
    |> in_panel(&fill_in(&1, "Time", with: "18:00"))
    |> assert_has("#save", text: "Turn on until 18:00")
    |> in_panel(&fill_in(&1, "Day", with: "2026-01-06"))
    |> assert_has("#save", text: "Turn on until 18:00 tomorrow")
    |> in_panel(&fill_in(&1, "Day", with: "2026-02-02"))
    |> assert_has("#save", text: "Turn on until 18:00, 2 February")
    |> in_panel(&fill_in(&1, "Day", with: "2026-01-04"))
    |> assert_has("#save", text: "Turn on", exact: true)
    |> assert_has("#sentence", text: "That time has passed. Choose a later time.")
    |> screenshot("main_button.png")
  end

  test "a stop time is typed in the viewer's own time zone", %{conn: conn} do
    start()

    conn
    |> manage()
    |> in_panel(fn conn ->
      conn |> fill_in("Day", with: "2026-01-06") |> fill_in("Time", with: "17:30")
    end)
    |> assert_has("#choice-until:checked")
    |> assert_has("#sentence", text: "It will stop tomorrow at 17:30.")
    |> screenshot("set_stop_time.png")
    |> save()
    |> assert_has("#{@row} [data-role=stop]", text: "tomorrow at 17:30")

    assert open_run("i-1").stop_at == ~U[2026-01-06 22:30:00.000000Z]
  end

  test "a start can have a length", %{conn: conn} do
    conn
    |> manage()
    |> in_panel(&click_button(&1, "Fewer hours"))
    |> assert_has("#sentence", text: "It will stop today at 12:00.")
    |> in_panel(&click_button(&1, "Turn on"))
    |> assert_has("#{@row} [data-role=stop]", text: "today at 12:00")

    assert open_run("i-1").stop_at == utc("17:00")
  end

  test "S9 time in the past: refused with a clear message", %{conn: conn} do
    start()

    conn
    |> manage()
    |> in_panel(&fill_in(&1, "Time", with: "09:00"))
    |> assert_has("#sentence", text: "That time has passed. Choose a later time.")
    |> save()
    |> assert_has("#sentence[role=alert]", text: "That time has passed")
    |> assert_has("#{@row} [data-role=stop]", text: "today at 13:00")
    |> assert_has("#until-time", value: "09:00")
    |> screenshot("s9_time_in_the_past.png")

    assert open_run("i-1").stop_at == utc("18:00")
  end

  test "S10 late extension: before the stop it wins, after it is refused", %{conn: conn} do
    start()
    at("18:00")

    conn =
      conn
      |> manage()
      |> choice("Add hours")
      |> save()
      |> assert_has("#{@row} [data-role=stop]", text: "today at 14:00")

    Tick.run()
    assert sent(:stop) == []

    FakeProvider.lag(:stop, :never)

    conn = conn |> choice("Add hours") |> assert_has("#sentence", text: "today at 15:00")
    at("19:00")
    Tick.run()

    conn
    |> assert_has("#{@row} [data-role=stop]", text: "Stop sent")
    |> save()
    |> assert_has("#sentence[role=alert]", text: "already been sent")
    |> assert_has("#save[disabled]", text: "Turn on")
    |> assert_has("#stop-now[disabled]")
    |> screenshot("s10_too_late.png")
  end

  test "S20 stop keeps failing: the error shows and the user can try again", %{conn: conn} do
    start()
    FakeProvider.fail([call: :stop], "UnauthorizedOperation")
    tick_until("18:15")

    conn =
      conn
      |> manage()
      |> assert_has(~s(#{@row} [data-role=power-error][title*="UnauthorizedOperation"]))
      |> assert_has("#{@row}", text: "Stop failed")
      |> assert_has("#notice", text: "UnauthorizedOperation")
      |> assert_has("#sentence",
        text: "The last stop failed. Choose a new stop time, or stop it now."
      )
      |> save()
      |> refute_has("#choices :checked")
      |> screenshot("s20_stop_failed.png")

    FakeProvider.recover()

    conn
    |> in_panel(&click_button(&1, "Stop now"))
    |> within("dialog[open]", &click_button(&1, "Stop i-1"))
    |> assert_has("#{@row} [data-role=state]", text: "Stopped")
    |> refute_has("#{@row} [data-role=power-error]")
  end

  test "S1 example day: extended, then warned with a link that changes nothing", %{conn: conn} do
    schedule("i-1", cron: "0 9 * * *", timezone: "Europe/London")
    FakeClock.set(~U[2026-01-06 09:00:00Z])
    Tick.run()
    FakeClock.set(~U[2026-01-06 10:00:00Z])

    conn =
      conn
      |> manage()
      |> assert_has("#{@row} [data-role=stop]", text: "today at 07:00")
      |> choice("Add hours")
      |> save()
      |> assert_has("#{@row} [data-role=stop]", text: "today at 08:00")
      |> assert_has("#schedules", text: "Every day, 09:00 to 12:00")

    FakeClock.set(~U[2026-01-06 12:45:00Z])
    Tick.run()
    assert [%{target: {:user, "sam@example.com"}, message: message}] = FakeNotifier.messages()
    assert message =~ "13:00 (Europe/London)"
    assert [_, link] = Regex.run(~r"(http\S+)", message)

    conn
    |> open(URI.parse(link).path)
    |> assert_has("h1", text: "i-1")
    |> assert_has("#sentence", text: "No change.")
    |> screenshot("s1_link_from_slack.png")

    assert open_run("i-1").stop_at == ~U[2026-01-06 13:00:00.000000Z]
    FakeClock.set(~U[2026-01-06 13:00:00Z])
    Tick.run()
    assert sent(:stop) == ["13:00"]
    event_arrives("i-1")

    conn
    |> assert_has("#manage", text: "Next start: tomorrow at 04:00")
  end

  test "S19 Slack down: the instance shows that nobody was warned", %{conn: conn} do
    start()
    conn = manage(conn)
    before = places(conn)
    FakeNotifier.fail("invalid_auth")
    tick_until("17:46")

    conn
    |> assert_has("#notice", text: "Nobody could be warned on Slack")
    |> assert_has("#notice", text: "invalid_auth")
    |> assert_nothing_moved(before)
    |> screenshot("s19_slack_down.png")
  end

  test "S26 start never confirmed: the symbol appears, then clears", %{conn: conn} do
    FakeProvider.lag(:start, :never)
    start()
    tick_until("15:15")

    conn =
      conn
      |> open()
      |> assert_has("#{@row} [data-role=power-error]")
      |> assert_has("#{@row}", text: "Start failed")
      |> screenshot("s26_start_failed.png")

    FakeProvider.change_instance("i-1", state: :running)
    event_arrives("i-1")

    conn
    |> refute_has("#{@row} [data-role=power-error]")
    |> assert_has("#{@row} [data-role=stop]", text: "today at 13:15")
  end

  @tag browser_context_opts: [
         viewport: %{width: 800, height: 900},
         timezone_id: "America/New_York",
         extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
       ]
  test "on a narrow screen Manage opens the instance's page", %{conn: conn} do
    start()

    conn
    |> open()
    |> click_link("Manage i-1")
    |> assert_has("h1", text: "i-1")
    |> choice("Keep on")
    |> save()
    |> assert_has("#manage [data-role=stop]", text: "∞ No stop time")
    |> screenshot("narrow_manage.png")
  end

  test "S23 taken off the scheduler: the instance leaves the list", %{conn: conn} do
    start()
    tick_until("17:59")
    conn = manage(conn)
    FakeProvider.change_instance("i-1", tags: %{"InstanceScheduler" => "false"})
    event_arrives("i-1", kind: :tag_change)

    conn
    |> refute_has(@row)
    |> assert_has("#manage", text: "Choose Manage")
    |> screenshot("s23_off_the_scheduler.png")

    tick_until("18:05")
    assert sent(:stop) == []
  end
end
