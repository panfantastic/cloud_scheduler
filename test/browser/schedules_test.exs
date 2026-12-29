defmodule CloudSchedulerWeb.Browser.SchedulesTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{FakeClock, FakeProvider, Scheduling, Tick}

  @moduletag :capture_log
  @moduletag browser_context_opts: [
               timezone_id: "Europe/London",
               locale: "en-GB",
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  @row ~s([data-instance="i-1"])

  setup do
    # Nobody here has a special role.
    put_setting(:account_admin_emails, [])
    account(regions: ["eu-west-2"])
    at("15:00")
    cloud_instance("i-1", region: "eu-west-2")
    Tick.start()
  end

  defp open(conn, path) do
    conn |> visit(path) |> assert_has("[data-phx-main].phx-connected")
  end

  defp adding(conn),
    do: conn |> open("/?manage=#{seen("i-1").id}") |> click_link("Add a schedule") |> ready()

  defp ready(conn),
    do: conn |> assert_has("#editor-heading:focus") |> assert_has("#save-schedule")

  # The only schedule, from the panel.
  defp edit(conn),
    do:
      conn
      |> click_link("#edit-schedules", "Edit")
      |> click_link("#schedules a", "Edit")
      |> ready()

  defp more_hours(conn), do: in_modal(conn, &click_button(&1, "More hours"))
  defp in_modal(conn, act), do: within(conn, "#schedules-modal", act)
  defp put(conn, selector, label, value), do: fill_in(conn, selector, label, with: value)
  defp saved, do: Scheduling.list_schedules!(seen("i-1").id)

  defp weekdays(user \\ user()),
    do: schedule("i-1", [cron: "0 9 * * 1-5", timezone: "Europe/London"], user)

  test "S15 scheduled and ad hoc: started by hand, it still shows its schedule", %{conn: conn} do
    weekdays()

    conn =
      conn
      |> open("/")
      |> click_link("Manage i-1")
      |> assert_has("#choice-follow[disabled]")
      |> assert_has("#manage", text: "Weekdays, 09:00 to 12:00")
      |> assert_has("#manage", text: "Next start: tomorrow at 09:00")
      |> assert_has("#notice", text: "Turning it on now does not change the schedule.")
      |> within("#manage", &click_button(&1, "Turn on"))
      |> assert_has("#{@row} [data-role=stop]", text: "today at 18:00")
      |> assert_has("#{@row} [data-role=schedule]", text: "Scheduled: weekdays, 09:00 to 12:00")
      |> click_button("Back to the choices")
      |> click_link("#edit-schedules", "Edit")
      |> assert_has("#list-heading:focus", text: "Schedules for i-1")
      |> assert_has("#schedules", text: "Weekdays, 09:00 to 12:00")
      |> assert_has("#schedules", text: "Tomorrow at 09:00")
      |> assert_has("#schedules", text: "Europe/London")
      |> assert_has("#schedules", text: "0 9 * * 1-5")
      |> screenshot("s15_scheduled_and_ad_hoc.png")
      |> click_link("Close")
      |> assert_has("#edit-schedules:focus")

    tick_until("18:01")
    FakeClock.set(~U[2026-01-06 09:00:00Z])
    Tick.run()

    conn
    |> assert_has("#{@row} [data-role=state]", text: "Running")
    |> assert_has("#{@row} [data-role=stop]", text: "today at 12:00")
    |> assert_has("#choice-follow:checked")
  end

  test "S34 follow the schedule: offered only while a scheduled time is under way", %{conn: conn} do
    FakeClock.set(~U[2026-01-06 08:59:00Z])
    schedule("i-1", timezone: "Europe/London")
    FakeClock.set(~U[2026-01-06 09:00:00Z])
    Tick.run()
    FakeClock.set(~U[2026-01-06 10:00:00Z])
    later = &Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: &1}, actor: user())
    later.(~U[2026-01-06 15:00:00Z])

    conn =
      conn
      |> open("/")
      |> click_link("Manage i-1")
      |> assert_has("#choice-until:checked")
      |> within("#manage", &choose(&1, "Follow the schedule", []))
      |> assert_has("#sentence", text: "It will stop today at 12:00.")
      |> screenshot("s34_follow_the_schedule.png")
      |> click_button("Save")
      |> assert_has("#{@row} [data-role=stop]", text: "today at 12:00")
      |> click_button("Back to the choices")
      |> assert_has("#choice-follow:checked")

    later.(~U[2026-01-06 15:00:00Z])
    FakeClock.set(~U[2026-01-06 12:00:00Z])
    event_arrives("i-1", region: "eu-west-2")

    conn
    |> assert_has("#choice-follow[disabled]")
    |> assert_has("#manage", text: "Next start: tomorrow at 09:00")
  end

  test "S24 off the schedule: it no longer shows one, and starts by hand", %{conn: conn} do
    weekdays()

    conn
    |> open("/")
    |> click_link("Manage i-1")
    |> edit()
    |> assert_has("[data-tip='Remove schedule'] .hero-trash")
    |> click_button("Remove schedule")
    |> assert_has("#ask-remove-heading:focus", text: "Remove this schedule?")
    |> assert_has("dialog[open]", text: "Weekdays, 09:00 to 12:00. The instance keeps running")
    |> screenshot("s24_remove_asked.png")
    |> within("dialog[open]", &click_button(&1, "Remove schedule"))
    |> assert_has("#schedules", text: "It starts only when someone starts it.")
    |> assert_has("#said", text: "Removed.")
    |> assert_has(@row, text: "No schedule")
    |> screenshot("s24_off_the_schedule.png")
    |> click_link("Close")
    |> assert_has("#manage", text: "It starts only when someone starts it.")
    |> within("#manage", &click_button(&1, "Turn on"))
    |> assert_has("#{@row} [data-role=state]", text: "Running")

    assert Scheduling.list_schedules!(seen("i-1").id) == []
  end

  test "several schedules each have their own link", %{conn: conn} do
    weekdays()
    schedule("i-1", cron: "0 20 * * 6", run_minutes: 60)

    conn
    |> open("/")
    |> assert_has("#{@row} [data-role=schedule]", text: "2 schedules, next tomorrow at 09:00")
    |> click_link("Manage i-1")
    |> assert_has("#manage", text: "2 schedules, next tomorrow at 09:00")
    |> click_link("#edit-schedules", "Edit")
    |> assert_has("#schedules", text: "Sat, 20:00 to 21:00")
    |> assert_has("#schedules a", text: "Edit", count: 2)
    |> assert_has("#schedules a", text: "Add a schedule")
    |> screenshot("several_schedules.png")
  end

  test "S16 any user edits: a schedule made by someone else", %{conn: conn} do
    weekdays(user("alex@example.com"))

    conn
    |> open("/instances/#{seen("i-1").id}")
    |> assert_has("#manage", text: "Weekdays, 09:00 to 12:00")
    |> click_link("#edit-schedules", "Edit")
    |> assert_has("#schedules", text: "alex@example.com")
    |> click_link("#schedules a", "Edit")
    |> ready()
    |> assert_has("#editor-heading", text: "Edit schedule")
    |> assert_has("#kind-repeating:checked")
    |> more_hours()
    |> more_hours()
    |> assert_has("#schedule-sentence", text: "It will run weekdays, 09:00 to 13:00.")
    |> screenshot("s16_edit_schedule.png")
    |> click_button("Save schedule")
    |> assert_has("#said", text: "Saved.")
    |> assert_has("#schedules", text: "Weekdays, 09:00 to 13:00")
    |> assert_has("#schedules", text: "sam@example.com")
    |> screenshot("s16_edited.png")

    assert [%{run_minutes: 240}] = saved()
  end

  test "S36 once: added in the panel, runs once, then it is gone", %{conn: conn} do
    conn =
      conn
      |> adding()
      |> assert_has("#kind-once:checked")
      |> assert_has("#schedule-sentence", text: "It will run once: tomorrow, 09:00 to 12:00.")
      |> assert_has("#schedule-sentence", text: "It will not repeat.")
      |> put("#once-time", "Start time", "10:00")
      |> assert_has("#schedule-sentence", text: "It will run once: tomorrow, 10:00 to 13:00.")
      |> screenshot("s36_add_once.png")
      |> click_button("Add schedule")
      |> assert_has("#schedules h3", text: "Once")
      |> assert_has("#schedules", text: "Tuesday 6 January, 10:00 to 13:00")
      |> refute_has("#schedules", text: "Cron")
      |> assert_has("#{@row} [data-role=schedule]", text: "Scheduled once: tomorrow at 10:00")
      |> screenshot("s36_added.png")

    assert [%{cron: nil, start_at: ~U[2026-01-06 10:00:00.000000Z], run_minutes: 180}] = saved()

    FakeClock.set(~U[2026-01-06 10:00:00Z])
    Tick.run()

    conn
    |> assert_has("#{@row} [data-role=state]", text: "Running")
    |> assert_has("#{@row} [data-role=stop]", text: "today at 13:00")

    FakeClock.set(~U[2026-01-06 13:00:00Z])
    Tick.run()
    event_arrives("i-1", region: "eu-west-2")

    conn
    |> assert_has("#{@row} [data-role=state]", text: "Stopped")
    |> assert_has(@row, text: "No schedule")

    assert saved() == []
  end

  test "S37 once, refused: a start in the past isn't saved", %{conn: conn} do
    conn
    |> adding()
    |> put("#once-date", "Day", "2026-01-05")
    |> assert_has("#schedule-sentence", text: "That time has passed. Choose a later time.")
    |> assert_has("#save-schedule[disabled]")
    |> screenshot("s37_refused.png")
    |> put("#once-date", "Day", "9999-12-31")
    |> assert_has("#schedule-sentence", text: "That day is too far away.")
    |> put("#once-date", "Day", "")
    |> assert_has("#schedule-sentence", text: "Choose a day and a start time.")
    |> assert_has("#save-schedule[disabled]")

    assert saved() == []
  end

  test "S38 two views: weekdays with a time, and the cron line", %{conn: conn} do
    conn
    |> adding()
    |> uncheck("Fri", exact: true)
    |> assert_has("#kind-repeating:checked")
    |> assert_has("#cron[value='0 9 * * 1,2,3,4']")
    |> assert_has("#schedule-sentence", text: "Mon, Tue, Wed, Thu, 09:00 to 12:00.")
    |> assert_has("#schedule-sentence", text: "Next start: tomorrow at 09:00.")
    |> put("#day-time", "Start time", "08:30")
    |> assert_has("#cron[value='30 8 * * 1,2,3,4']")
    |> put("#cron", "Or type a cron line", "15 10 * * 6,0")
    |> assert_has("#day-time[value='10:15']")
    |> assert_has(".day:has(:checked)", count: 2)
    |> assert_has("#schedule-sentence", text: "It will run weekends, 10:15 to 13:15.")
    |> screenshot("s38_repeating.png")
    # Half typed: the weekdays stay as they were.
    |> put("#cron", "Or type a cron line", "15 10 * *")
    |> assert_has("#schedule-sentence", text: "five")
    |> assert_has(".day:has(:checked)", count: 2)
    |> assert_has("#save-schedule[disabled]")
    |> screenshot("s38_mistake.png")
    |> put("#cron", "Or type a cron line", "")
    |> assert_has("#schedule-sentence", text: "Type a cron line, or press a day.")
    |> put("#cron", "Or type a cron line", "0 9 1 * *")
    |> assert_has("#schedule-sentence", text: "It will start at the cron times, for 3 hours.")
    |> assert_has("#schedule-sentence", text: "Next start: on Sun 1 Feb at 09:00.")
    |> refute_has(".day:has(:checked)")
    |> click_button("Add schedule")
    |> assert_has("#schedules h3", text: "Repeating")
    |> assert_has("#schedules", text: "At cron times 0 9 1 * * for 3 hours")

    assert [%{cron: "0 9 1 * *", start_at: nil, timezone: "Europe/London"}] = saved()
  end

  @tag browser_context_opts: [
         timezone_id: "Europe/London",
         locale: "en-US",
         extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
       ]
  test "S43 24-hour clock: in the schedule editor, in a US browser", %{conn: conn} do
    conn
    |> adding()
    # The browser would show a time field of its own with AM and PM.
    |> refute_has("input[type=time]")
    |> put("#once-time", "Start time", "14:30")
    |> assert_has("#schedule-sentence", text: "It will run once: tomorrow, 14:30 to 17:30.")
    |> put("#once-time", "Start time", "2:30 PM")
    |> assert_has("#schedule-sentence", text: "Type the time on a 24-hour clock, such as 14:30.")
    |> screenshot("s43_mistake.png")
    |> assert_has("#save-schedule[disabled]")
    |> assert_has("#once-time", value: "2:30 PM")
    |> put("#day-time", "Start time", "25:00")
    |> assert_has("#kind-repeating:checked")
    |> assert_has("#schedule-sentence", text: "Type the time on a 24-hour clock, such as 14:30.")
    # Half typed: the cron line stays, but isn't saved.
    |> assert_has("#cron[value='0 9 * * 1-5']")
    |> assert_has("#save-schedule[disabled]")
    |> tap(fn _conn -> assert saved() == [] end)
    |> put("#day-time", "Start time", "")
    |> assert_has("#schedule-sentence", text: "Choose a start time.")
    |> put("#day-time", "Start time", "0930")
    |> assert_has("#cron[value='30 9 * * 1-5']")
    |> assert_has("#schedule-sentence", text: "It will run weekdays, 09:30 to 12:30.")
    |> screenshot("s43_schedule.png")
    |> click_button("Add schedule")
    |> assert_has("#schedules", text: "Weekdays, 09:30 to 12:30")

    assert [%{cron: "30 9 * * 1-5"}] = saved()
  end

  test "no days, and another time zone", %{conn: conn} do
    conn = adding(conn)

    conn =
      Enum.reduce(~w(Mon Tue Wed Thu Fri), conn, fn day, conn ->
        conn |> uncheck(day, exact: true) |> refute_has(".day:has(:checked)", text: day)
      end)

    conn
    |> assert_has("#schedule-sentence", text: "Choose at least one day, or type a cron line.")
    |> check("Sat", exact: true)
    |> choose_zone("#timezone", "America/New_York")
    |> assert_has("#schedule-sentence", text: "It will run Sat, 09:00 to 12:00.")
    |> assert_has("#schedule-sentence",
      text: "Next start: on Sat 10 Jan at 14:00 (Europe/London time)."
    )
    |> in_modal(&click_button(&1, "Fewer hours"))
    |> assert_has("#schedule-sentence", text: "09:00 to 11:30.")
    |> click_button("Add schedule")
    |> assert_has("#schedules", text: "Sat, 09:00 to 11:30")

    assert [%{cron: "0 9 * * 6", run_minutes: 150, timezone: "America/New_York"}] = saved()
  end

  test "S33 no accidents: Enter saves nothing, a double click adds one", %{conn: conn} do
    conn =
      conn
      |> adding()
      |> press("#once-time", "Enter")
      |> press("#cron", "Enter")

    # Long enough for a page to load again, which would lose what was typed.
    Process.sleep(500)
    conn = assert_has(conn, "#save-schedule")
    assert saved() == []

    conn
    |> assert_has("#editor-heading")
    |> evaluate(
      ~s|document.querySelector("#save-schedule").click(); document.querySelector("#save-schedule").click()|
    )
    |> assert_has("#schedules h3", count: 1)

    assert [_only_one] = saved()
    assert sent(:start) == []
  end

  test "S76 lit for a change: a schedule's Save", %{conn: conn} do
    weekdays()

    conn =
      conn
      |> open("/?manage=#{seen("i-1").id}")
      |> edit()
      |> assert_has("#save-schedule[disabled]", text: "Save schedule")
      |> assert_has("#schedule-unsaved", text: "No changes to save.")
      |> screenshot("s76_schedule.png")

    before = places(conn)

    conn =
      conn
      |> more_hours()
      |> assert_has("#save-schedule:enabled")
      |> refute_has("#schedule-unsaved", text: "No changes")

    assert places(conn) == before

    # The other kind is another schedule, and going back takes that away again.
    conn
    |> in_modal(&click_button(&1, "Fewer hours"))
    |> assert_has("#save-schedule[disabled]")
    |> choose("Once")
    |> assert_has("#save-schedule:enabled")
    |> choose("Repeating")
    |> assert_has("#save-schedule[disabled]")
    # The same time in other words is no change, and a mistake isn't "no changes".
    |> put("#day-time", "Start time", "0900")
    |> assert_has("#schedule-unsaved", text: "No changes to save.")
    |> put("#day-time", "Start time", "25:00")
    |> assert_has("#schedule-sentence", text: "24-hour clock")
    |> refute_has("#schedule-unsaved", text: "No changes")
    |> put("#day-time", "Start time", "09:00")
    |> put("#cron", "Or type a cron line", "nonsense")
    |> assert_has("#schedule-sentence", text: "The cron line")
    |> assert_has("#save-schedule[disabled]")
    |> open("/?manage=#{seen("i-1").id}&schedule=#{Ash.UUID.generate()}")
    |> assert_has("#schedule-sentence", text: "Someone has removed this schedule.")
    |> assert_has("#save-schedule[disabled]")
    |> open("/?manage=#{seen("i-1").id}&schedule=new")
    |> ready()
    |> assert_has("#save-schedule:enabled", text: "Add schedule")
    |> put("#once-date", "Day", "2026-01-01")
    |> assert_has("#save-schedule[disabled]")
  end

  test "Cancel changes nothing, and following a link saves nothing", %{conn: conn} do
    weekdays()

    conn
    |> open("/instances/#{seen("i-1").id}?schedule=new")
    |> ready()
    |> click_link("Cancel")
    |> click_link("#schedules a", "Edit")
    |> ready()
    |> more_hours()
    |> click_link("Cancel")
    |> assert_has("#schedules", text: "Weekdays, 09:00 to 12:00")
    |> refute_has("#schedule-form")

    assert [%{run_minutes: 180}] = saved()
  end

  test "S35 nothing moves: in the editor", %{conn: conn} do
    weekdays()
    conn = conn |> open("/?manage=#{seen("i-1").id}") |> edit()
    before = places(conn)
    assert map_size(before) >= 16

    for change <- [
          &put(&1, "#cron", "Or type a cron line", "nonsense"),
          &assert_has(&1, "#save-schedule[disabled]"),
          &put(&1, "#cron", "Or type a cron line", "0 9 1 * *"),
          &put(&1, "#once-date", "Day", "2026-01-01"),
          &put(&1, "#once-date", "Day", "2026-12-30"),
          &more_hours(&1),
          &choose_zone(&1, "#timezone", "America/Argentina/Buenos_Aires"),
          fn conn ->
            FakeProvider.change_instance("i-1", state: :running)
            event_arrives("i-1", region: "eu-west-2")
            assert_has(conn, "#{@row} [data-role=state]", text: "Running")
          end
        ] do
      change.(conn)
      Process.sleep(400)
      assert places(conn) == before
    end

    # What was chosen is still there after the live update.
    conn
    |> assert_has("#kind-once:checked")
    |> assert_has("#once-date[value='2026-12-30']")
    |> assert_has("#cron[value='0 9 1 * *']")
    |> assert_has("#schedule-form", text: "3.5 hours")
  end

  test "what was typed survives a lost connection", %{conn: conn} do
    conn
    |> adding()
    |> more_hours()
    |> put("#once-date", "Day", "2026-01-20")
    |> put("#cron", "Or type a cron line", "0 7 * * 6")
    |> assert_has("#schedule-sentence", text: "It will run Sat, 07:00 to 10:30.")
    |> evaluate("window.liveSocket.disconnect(() => window.liveSocket.connect())")
    |> then(fn conn -> Process.sleep(1000) && conn end)
    |> assert_has("[data-phx-main].phx-connected")
    |> assert_has("#schedule-sentence", text: "It will run Sat, 07:00 to 10:30.")
    |> assert_has("#once-date[value='2026-01-20']")
    |> click_button("Add schedule")
    |> assert_has("#schedules", text: "Sat, 07:00 to 10:30")

    assert [%{cron: "0 7 * * 6", run_minutes: 210}] = saved()
  end

  test "S16 any user edits: someone else's change isn't lost", %{conn: conn} do
    schedule = weekdays()

    conn =
      conn
      |> open("/?manage=#{seen("i-1").id}&schedule=#{schedule.id}")
      |> ready()
      |> more_hours()

    Scheduling.update_schedule!(schedule, %{cron: "0 10 * * *"}, actor: user("alex@example.com"))

    conn
    |> click_button("Save schedule")
    |> assert_has("[role=alert]", text: "Someone else has changed this schedule.")
    |> screenshot("schedule_changed.png")
    |> click_link("Cancel")
    |> assert_has("#schedules", text: "Every day, 10:00 to 13:00")

    assert [%{cron: "0 10 * * *", run_minutes: 180}] = saved()
  end

  test "a new length leaves the exact start alone, and any time zone can be found again",
       %{conn: conn} do
    # The second 01:30 of the night the clocks go back
    start_at = ~U[2026-10-25 01:30:20.000000Z]
    schedule = schedule("i-1", cron: nil, start_at: start_at, timezone: "Europe/London")

    conn
    |> open("/?manage=#{seen("i-1").id}&schedule=#{schedule.id}")
    |> ready()
    |> choose_zone("#timezone", "Europe/Oslo")
    |> assert_has("#schedule-sentence", text: "It will run once")
    |> choose_zone("#timezone", "Europe/London")
    |> more_hours()
    |> click_button("Save schedule")
    |> assert_has("#schedules", text: "Sunday 25 October, 01:30 to 05:00")

    assert [%{start_at: ^start_at, run_minutes: 210}] = saved()
  end

  test "a malformed address shows no editor", %{conn: conn} do
    for path <- ["/?manage=#{seen("i-1").id}&", "/instances/#{seen("i-1").id}?"] do
      conn |> open(path <> "schedule[a]=b") |> assert_has("#choices")
    end
  end

  test "S65 schedules in a modal: one view at a time, and nothing beside it moves",
       %{conn: conn} do
    weekdays()
    conn = conn |> open("/?manage=#{seen("i-1").id}") |> assert_has("#choice-follow[disabled]")

    conn =
      conn
      |> click_link("#edit-schedules", "Edit")
      |> assert_has("#list-heading:focus", text: "Schedules for i-1")
      |> screenshot("s65_list.png")

    panel = boxes(conn, "#manage button, #manage a, #manage input, [data-instance]")
    [[x, y, width, _height]] = boxes(conn, "#schedules-modal")

    # Clicking outside does nothing, and Escape does what Cancel or Close does.
    conn
    |> evaluate("document.querySelector('#schedules-modal').click()")
    |> assert_has("dialog[open] #list-heading")
    |> click_link("#schedules a", "Edit")
    |> ready()
    |> screenshot("s65_editor.png")

    assert [[^x, ^y, ^width, _]] = boxes(conn, "#schedules-modal")

    conn =
      conn
      |> click_button("Remove schedule")
      |> assert_has("#ask-remove-heading:focus")
      |> assert_has("dialog[open]", count: 1)

    assert [[^x, ^y, ^width, _]] = boxes(conn, "#schedules-modal")

    conn
    |> press("#ask-remove-heading", "Escape")
    |> assert_has("#editor-heading:focus")
    |> press("#editor-heading", "Escape")
    |> assert_has("#list-heading:focus")
    |> press("#list-heading", "Escape")
    |> refute_has("#schedules-modal")
    |> assert_has("#edit-schedules:focus")

    assert boxes(conn, "#manage button, #manage a, #manage input, [data-instance]") == panel
    assert [_still_there] = saved()
  end

  test "S65 schedules in a modal: the first one opens the editor", %{conn: conn} do
    conn =
      conn
      |> open("/?manage=#{seen("i-1").id}")
      |> assert_has("#manage", text: "It starts only when someone starts it.")
      |> click_link("Add a schedule")
      |> ready()

    # Two parts with one ID would get each other's changes.
    assert_ids_once(conn)

    conn
    |> click_link("Cancel")
    |> refute_has("#schedules-modal")
    |> assert_has("#edit-schedules:focus")
    |> click_link("Add a schedule")
    |> ready()
    |> click_button("Add schedule")
    |> assert_has("#list-heading:focus")
    |> assert_has("#said", text: "Added.")
    |> click_link("Close")
    |> assert_has("#manage", text: "Once: Tuesday 6 January, 09:00 to 12:00")
    |> assert_has("#edit-schedules", text: "Edit")
  end

  test "S66 time picker: in the editor it changes the cron line, and saves nothing",
       %{conn: conn} do
    conn
    |> adding()
    |> click("#day-time-open")
    |> assert_has("#day-time-picker [data-part=hour]:focus")
    |> press("#day-time-picker [data-part=hour]", "ArrowDown")
    |> assert_has("#cron[value='0 10 * * 1-5']")
    |> press("#day-time-picker [data-part=minute]", "ArrowUp")
    |> assert_has("#cron[value='59 10 * * 1-5']")
    |> assert_has("#kind-repeating:checked")
    |> assert_has("#schedule-sentence", text: "It will run weekdays, 10:59 to 13:59.")
    |> screenshot("s66_editor.png")
    # Escape closes the picker alone.
    |> press("#day-time-picker [data-part=minute]", "Escape")
    |> refute_has("#day-time-picker:popover-open")
    |> assert_has("#day-time-open:focus")
    |> assert_has("#editor-heading")

    assert saved() == []
  end

  defp assert_ids_once(conn) do
    test = self()

    evaluate(
      conn,
      """
      const ids = [...document.querySelectorAll("[id]")].map(el => el.id)
      ids.filter((id, i) => ids.indexOf(id) !== i)
      """,
      &send(test, {:twice, &1})
    )

    assert_receive {:twice, []}
  end

  defp boxes(conn, selector) do
    test = self()

    evaluate(
      conn,
      """
      [...document.querySelectorAll(#{inspect(selector)})]
        .filter(el => el.checkVisibility())
        .map(el => el.getBoundingClientRect())
        .map(r => [r.x + scrollX, r.y + scrollY, r.width, r.height].map(Math.round))
      """,
      &send(test, {:boxes, &1})
    )

    assert_receive {:boxes, boxes}
    boxes
  end

  # Where every control is in the editor, and every instance in the list. The modal can
  # scroll, so its own controls are measured from its heading.
  defp places(conn) do
    test = self()

    evaluate(
      conn,
      """
      const top = document.querySelector("#editor-heading").getBoundingClientRect()
      Object.fromEntries([...document.querySelectorAll("#schedules-modal :is(input:not([type=hidden]), button:not([hidden]), a, select), [data-instance]")]
        .filter(el => !el.closest("[popover]"))
        .map((el, i) => {
          const r = el.getBoundingClientRect()
          const from = el.dataset.instance ? {x: -scrollX, y: -scrollY} : top
          return [i, [r.x - from.x, r.y - from.y, r.width, r.height].map(Math.round)]
        }))
      """,
      &send(test, {:places, &1})
    )

    assert_receive {:places, places}
    places
  end

  test "S59 a region's own time: a new schedule starts out with it, and says why", %{conn: conn} do
    put_setting(:default_timezone, "Asia/Tokyo")
    other = "222222222222"
    account(name: "Other", account_ref: other, regions: ["ap-southeast-2", "xx-moon-1"])
    cloud_instance("i-2", account_ref: other, region: "ap-southeast-2")
    cloud_instance("i-3", account_ref: other, region: "xx-moon-1")
    Tick.run()
    add = &open(&1, "/?manage=#{seen(&2).id}&schedule=new")

    conn =
      conn
      |> add.("i-1")
      |> assert_has("#timezone", value: "Europe/London")
      |> assert_has("#timezone-why",
        text: "Europe/London is suggested because this instance is in eu-west-2."
      )
      |> add.("i-2")
      |> assert_has("#timezone", value: "Australia/Sydney")
      |> assert_has("#timezone-why",
        text: "Australia/Sydney is suggested because this instance is in ap-southeast-2."
      )
      |> screenshot("s59_sydney.png")
      |> add.("i-3")
      |> assert_has("#timezone", value: "Asia/Tokyo")
      |> assert_has("#timezone-why", text: "The app doesn't know the local time in xx-moon-1.")
      |> add.("i-2")

    before = places(conn)

    conn =
      conn
      |> choose_zone("#timezone", "Europe/London")
      |> assert_has("#timezone", value: "Europe/London")

    assert places(conn) == before

    conn
    |> choose_zone("#timezone", "Australia/Sydney")
    |> click_button("Add schedule")
    |> assert_has("#schedules", text: "Australia/Sydney")

    # 09:00 in Sydney in the summer.
    assert [%{timezone: "Australia/Sydney", start_at: ~U[2026-01-06 22:00:00.000000Z]} = schedule] =
             Scheduling.list_schedules!(seen("i-2").id)

    # A saved one keeps its own.
    Scheduling.update_schedule!(schedule, %{timezone: "America/New_York"}, actor: user())

    conn
    |> open("/?manage=#{seen("i-2").id}&schedule=#{schedule.id}")
    |> ready()
    |> assert_has("#timezone", value: "America/New_York")
    |> refute_has("#timezone-why")
  end

  test "saving a schedule that someone just removed says so", %{conn: conn} do
    schedule = weekdays()

    conn =
      conn
      |> open("/?manage=#{seen("i-1").id}&schedule=#{schedule.id}")
      |> ready()
      |> more_hours()

    Scheduling.delete_schedule!(schedule)
    FakeClock.advance(minute: 1)

    conn
    |> click_button("Save schedule")
    |> assert_has("[role=alert]", text: "Someone has removed this schedule.")
    |> screenshot("schedule_deleted.png")
    |> click_link("Cancel")
    |> assert_has("#schedules", text: "It starts only when someone starts it.")
  end
end
