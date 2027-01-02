defmodule CloudSchedulerWeb.Browser.RunsTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{FakeClock, FakeNotifier, FakeProvider, Inventory, Scheduling, Tick}

  @moduletag :capture_log

  # The browser is in New York, five hours behind UTC, so 18:00 UTC shows as 13:00.
  @moduletag browser_context_opts: [
               timezone_id: "America/New_York",
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  @row ~s([data-instance="i-1"])
  @panel "#manage"

  setup do
    account(specific_slack_channel: "ops")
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
  defp save(conn), do: in_panel(conn, &click_button(&1, "Save"))
  defp go_back(conn), do: in_panel(conn, &click_button(&1, "Back to the choices"))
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
    |> go_back()
    |> in_panel(&click_button(&1, "Stop now"))
    |> assert_has("dialog[open]", text: "Stop i-1 now?")
    |> screenshot("s11_stop_asked.png")
    |> within("dialog[open]", &click_button(&1, "Stop i-1"))
    |> refute_has("dialog[open]")
    |> assert_has("#{@row} [data-role=state]", text: "Stopped")
    |> refute_has("#{@row} [data-role=stop]")
    |> go_back()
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
    |> assert_has("#sentence", text: "It will stop today at 13:00. No change to save.")
    |> assert_has("#save[disabled]")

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
    |> assert_has("#save[disabled]", text: "Turn on", exact: true)
    |> assert_has("#sentence", text: "isn't running")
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
    |> assert_has("#save[disabled]", text: "Save", exact: true)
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
      |> assert_has("#outcome", text: "It will stop today at 13:00.")
      |> go_back()
      |> assert_has("#save", text: "Save", exact: true)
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

  test "S44 says what happened: a start, a new stop and a stop, and nothing moves", %{conn: conn} do
    conn = conn |> manage() |> choice("Keep on")
    before = places(conn)
    size = panel_size(conn)

    conn =
      conn
      |> in_panel(&click_button(&1, "Turn on"))
      |> assert_has("#outcome", text: "i-1 is on.")
      |> assert_has("#outcome", text: "No stop time. It will stay on until someone stops it.")
      |> assert_has("#outcome-heading:focus")
      |> assert_nothing_moved(before)
      |> refute_has("#save:visible")
      |> refute_has("#stop-now:visible")
      |> screenshot("s44_started.png")

    assert panel_size(conn) == size

    # Live updates change what it says, and never bring the choices back.
    Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: utc("20:00")}, actor: user())

    conn =
      conn
      |> assert_has("#outcome", text: "It will stop today at 15:00.")
      |> go_back()
      |> assert_has("#choices legend:focus")
      |> refute_has("#outcome")
      |> assert_has("#choice-until:checked")
      |> assert_nothing_moved(before)
      |> choice("Keep on")
      |> save()
      |> assert_has("#outcome", text: "Saved.")
      |> screenshot("s44_saved.png")
      # The same link again shows the choices again.
      |> click_link("Manage i-1")
      |> refute_has("#outcome")
      |> assert_has("#choice-keep:checked")
      |> in_panel(&click_button(&1, "Stop now"))
      |> within("dialog[open]", &click_button(&1, "Stop i-1"))
      |> assert_has("#outcome", text: "i-1 has stopped.")
      |> screenshot("s44_stopped.png")

    assert panel_size(conn) == size

    conn
    |> click_link("Close")
    |> assert_has("#manage", text: "Choose Manage next to an instance")
  end

  test "S44 says what happened: a dry run sends nothing, and the choice stays", %{conn: conn} do
    put_setting(:power_actions, :dry_run)

    conn
    |> manage()
    |> choice("Keep on")
    |> in_panel(&click_button(&1, "Turn on"))
    |> assert_has("#outcome", text: "This is a dry run, so nothing was sent to AWS.")
    |> assert_has("#outcome", text: "i-1 was left as it is.")
    |> assert_has("#{@row} [data-role=state]", text: "Stopped")
    |> screenshot("s44_dry_run.png")
    |> go_back()
    |> assert_has("#choice-keep:checked")
    |> assert_has("#save", text: "Turn on with no stop time")

    assert sent(:start) == []
  end

  test "S44 says what happened: AWS refuses for now", %{conn: conn} do
    FakeProvider.fail([call: :start], "UnauthorizedOperation")

    conn
    |> manage()
    |> in_panel(&click_button(&1, "Turn on"))
    |> assert_has("#outcome", text: "The start hasn't worked yet.")
    |> assert_has("#outcome", text: "UnauthorizedOperation")
    |> assert_has("#outcome", text: "try again")
    # S45: it isn't starting either.
    |> assert_has("#{@row} [data-role=state]", text: "Stopped")
    |> screenshot("s44_refused.png")
    # What was saved is said, and then what was stopped.
    |> go_back()
    |> choice("Keep on")
    |> save()
    |> assert_has("#outcome", text: "Saved.")
    |> assert_has("#outcome", text: "No stop time.")
  end

  test "S44 says what happened: a stop after a refused start, and a refused stop", %{conn: conn} do
    FakeProvider.fail([call: :start], "UnauthorizedOperation")
    conn = conn |> manage() |> in_panel(&click_button(&1, "Turn on"))
    FakeProvider.lag(:start, :never)

    conn =
      conn
      |> assert_has("#outcome", text: "The start hasn't worked yet.")
      |> go_back()
      |> in_panel(&click_button(&1, "Stop now"))
      |> within("dialog[open]", &click_button(&1, "Stop i-1"))
      |> assert_has("#outcome-heading", text: "Stopping i-1.")
      |> refute_has("#outcome", text: "try again")

    FakeProvider.recover()
    FakeProvider.change_instance("i-1", state: :running)
    at("15:20")
    event_arrives("i-1")
    FakeProvider.fail([call: :stop], "UnauthorizedOperation")

    conn
    |> manage()
    |> assert_has("#{@row} [data-role=state]", text: "Running")
    |> in_panel(&click_button(&1, "Stop now"))
    |> within("dialog[open]", &click_button(&1, "Stop i-1"))
    |> assert_has("#outcome", text: "The stop hasn't worked yet.")
    |> assert_has("#outcome", text: "UnauthorizedOperation")
    |> assert_has("#manage [data-role=state]", text: "Running")
    |> screenshot("s44_stop_refused.png")
  end

  test "S44 says what happened: a dry stop", %{conn: conn} do
    start()
    put_setting(:power_actions, :dry_run)

    conn
    |> manage()
    |> in_panel(&click_button(&1, "Stop now"))
    |> within("dialog[open]", &click_button(&1, "Stop i-1"))
    |> assert_has("#outcome", text: "This is a dry run, so nothing was sent to AWS.")
    |> assert_has("#manage [data-role=state]", text: "Running")
    |> screenshot("s44_dry_stop.png")

    assert sent(:stop) == []
  end

  test "S44 says what happened: the question to stop still works when an answer arrives", %{
    conn: conn
  } do
    start()
    conn = conn |> manage() |> choice("Keep on")

    conn
    |> assert_has("#save:enabled")
    # Both at once, before the server has answered.
    |> evaluate(
      ~s|document.querySelector("#save").click(); document.querySelector("#stop-now").click()|
    )
    |> assert_has("#{@row} [data-role=stop]", text: "∞ No stop time")
    |> assert_has("dialog[open]", text: "Stop i-1 now?")
    |> within("dialog[open]", &click_button(&1, "Stop i-1"))
    |> assert_has("#outcome", text: "i-1 has stopped.")
    |> screenshot("s44_question_open.png")

    assert length(sent(:stop)) == 1
  end

  test "S44 says what happened: typing elsewhere isn't interrupted", %{conn: conn} do
    FakeProvider.hold(:get_instance)

    conn =
      conn
      |> manage()
      |> in_panel(&click_button(&1, "Turn on"))
      |> assert_has("#sentence", text: "One moment.")
      |> evaluate(~s|document.querySelector("input[name=search]").focus()|)
      |> assert_has("input[name=search]:focus")

    FakeProvider.release()

    conn
    |> assert_has("#outcome", text: "i-1 is on.")
    |> assert_has("input[name=search]:focus")
  end

  test "S45 starting and stopping: shown once AWS accepts", %{conn: conn} do
    FakeProvider.lag(:start, 1)
    FakeProvider.lag(:stop, 1)

    conn =
      conn
      |> manage()
      |> in_panel(&click_button(&1, "Turn on"))
      |> assert_has("#{@row} [data-role=state]", text: "Starting")
      |> assert_has("#manage [data-role=state]", text: "Starting")
      |> assert_has("#outcome", text: "Turning on i-1.")
      |> assert_has("#outcome", text: "It will stop today at 13:00.")
      |> assert_name_in_sight()
      |> screenshot("s45_starting.png")

    at("15:01")
    event_arrives("i-1")

    conn =
      conn
      |> assert_has("#{@row} [data-role=state]", text: "Running")
      |> assert_has("#outcome", text: "i-1 is on.")
      |> go_back()
      |> in_panel(&click_button(&1, "Stop now"))
      |> within("dialog[open]", &click_button(&1, "Stop i-1"))
      |> assert_has("#{@row} [data-role=state]", text: "Stopping")
      |> assert_has("#manage [data-role=state]", text: "Stopping")
      |> assert_has("#outcome", text: "Stopping i-1.")
      |> screenshot("s45_stopping.png")

    at("15:02")
    event_arrives("i-1")

    conn
    |> assert_has("#{@row} [data-role=state]", text: "Stopped")
    |> assert_has("#outcome", text: "i-1 has stopped.")
  end

  test "S60 on time: a stop that AWS refuses is still due", %{conn: conn} do
    start(%{minutes: 60})
    FakeProvider.fail([call: :stop], "UnauthorizedOperation")
    at("16:00")
    Tick.look()

    conn
    |> open()
    |> assert_has("#{@row} [data-role=state]", text: "Running")
    |> assert_has("#{@row} [data-role=stop]", text: "Stop is due")
  end

  test "S60 on time: a stop and a start by the app itself show at once", %{conn: conn} do
    slow = "222222222222"
    account(name: "Slow", account_ref: slow)
    cloud_instance("i-slow", account_ref: slow, state: :running)
    FakeProvider.change_instance("i-1", state: :running)
    event_arrives("i-1")
    Tick.run()
    schedule("i-1", cron: "0 20 * * *", timezone: "Etc/UTC")

    conn =
      conn
      |> visit("/?manage=#{seen("i-1").id}")
      |> assert_has("[data-phx-main].phx-connected")

    # Late, as when the app was busy: no stop time in the past without a word.
    at("18:00")
    Inventory.broadcast_change()

    conn =
      conn
      |> assert_has("#{@row} [data-role=stop]", text: "Stop is due")
      |> assert_has("#manage", text: "Stop is due")
      |> screenshot("s60_due.png")

    # Another account that is slow to answer doesn't hold up what is shown here.
    FakeProvider.lag(:stop, 1)
    FakeProvider.hold(:stop, slow)
    looking = Task.async(&Tick.look/0)

    conn =
      conn
      |> assert_has("#{@row} [data-role=state]", text: "Stopping")
      |> assert_has("#manage [data-role=state]", text: "Stopping")
      |> assert_has("#{@row} [data-role=stop]", text: "Stop sent")
      |> screenshot("s60_stopping.png")

    FakeProvider.release()
    Task.await(looking)
    at("18:01")
    event_arrives("i-1")
    conn = assert_has(conn, "#{@row} [data-role=state]", text: "Stopped")

    FakeProvider.lag(:start, 1)
    at("20:00")
    Tick.look()

    conn
    |> assert_has("#{@row} [data-role=state]", text: "Starting")
    |> assert_has("#manage [data-role=state]", text: "Starting")
  end

  test "S50 adding to ∞: it asks first, and says when it will stop", %{conn: conn} do
    start(%{stop_mode: :indefinite})

    conn =
      conn
      |> manage()
      |> assert_has("#choice-keep:checked")
      |> in_panel(&click_button(&1, "More hours"))
      |> save()
      |> assert_has("dialog[open]", text: "i-1 is set to keep on.")
      |> assert_has("dialog[open]", text: "It will now stop today at 12:00, 2 hours from now.")
      |> assert_has("dialog[open] button:focus", text: "Cancel")
      |> screenshot("s50_asked.png")
      |> within("dialog[open]", &click_button(&1, "Cancel"))
      |> refute_has("dialog[open]")
      |> refute_has("#outcome")

    assert open_run("i-1").stop_mode == :indefinite

    conn
    |> save()
    |> within("dialog[open]", &click_button(&1, "Save"))
    |> assert_has("#outcome", text: "It will stop today at 12:00.")

    assert open_run("i-1").stop_at == utc("17:00")
  end

  test "S50 adding to ∞: someone else changes the stop meanwhile", %{conn: conn} do
    start(%{stop_mode: :indefinite})

    conn =
      conn
      |> manage()
      |> in_panel(&click_button(&1, "More hours"))
      |> save()
      |> assert_has("dialog[open]", text: "2 hours from now")

    Scheduling.set_stop_time!(seen("i-1").id, %{stop_at: utc("23:00")}, actor: user())

    conn
    |> assert_has("dialog[open]", text: "Someone has given i-1 a stop time.")
    |> assert_has("dialog[open]", text: "It will now stop today at 20:00.")
    |> refute_has("dialog[open]", text: "from now")
    |> within("dialog[open]", &click_button(&1, "Cancel"))
    |> screenshot("s50_meanwhile.png")
  end

  test "S46 minutes for testing: only when the setting is on", %{conn: conn} do
    conn
    |> manage()
    |> assert_has("#choices", text: "For some hours")
    |> refute_has("#choices", text: "minutes")

    put_setting(:minutes_for_testing, true)

    conn =
      conn
      |> manage()
      |> assert_has("#choices", text: "For some minutes")
      |> refute_has("#choices", text: "hours")
      |> assert_has("#save", text: "Turn on for 5 minutes")

    conn =
      Enum.reduce(4..1//-1, conn, fn left, conn ->
        words = if left == 1, do: "1 minute", else: "#{left} minutes"

        conn
        |> in_panel(&click_button(&1, "Fewer minutes"))
        |> assert_has("#save", text: "Turn on for #{words}", exact: true)
      end)

    conn
    |> in_panel(&click_button(&1, "Fewer minutes"))
    |> in_panel(&click_button(&1, "More minutes"))
    |> assert_has("#save", text: "Turn on for 2 minutes")
    |> screenshot("s46_minutes.png")
    |> in_panel(&click_button(&1, "Turn on"))
    |> assert_has("#outcome", text: "It will stop today at 10:02.")
    |> go_back()
    |> choice("Add minutes")
    |> assert_has("#sentence", text: "It will stop today at 10:07.")

    tick_until("15:02")
    assert sent(:stop) == ["15:02"]
  end

  # The panel scrolls on its own, and the main button is at its end.
  defp assert_name_in_sight(conn) do
    evaluate(
      conn,
      """
      (() => {
        const name = document.querySelector("#manage h2").getBoundingClientRect()
        const panel = document.querySelector("#manage").getBoundingClientRect()
        return name.top >= panel.top && name.top >= 0 && name.bottom <= window.innerHeight
      })()
      """,
      &assert(&1 == true)
    )
  end

  defp panel_size(conn) do
    test = self()

    evaluate(
      conn,
      """
      (() => {
        const r = document.querySelector("#manage").getBoundingClientRect()
        return [r.width, r.height].map(Math.round)
      })()
      """,
      &send(test, {:panel, &1})
    )

    assert_receive {:panel, size}
    size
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
    |> assert_has("#outcome", text: "Saved.")
    |> go_back()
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
    |> go_back()
    |> assert_has("#choice-keep:checked")
    |> choice("Add hours")
    |> assert_has("#sentence", text: "It will stop today at 11:00.")
    |> save()
    |> within("dialog[open]", &click_button(&1, "Save"))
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
      |> assert_has("#outcome", text: "Saved.")
      |> assert_has("#outcome", text: "It will stop today at 14:00.")
      |> go_back()
      |> assert_has("#choice-until:checked")
      |> choice("Keep on")
      |> choice("Until a time")
      |> assert_has("#save[disabled]")
      |> assert_has("#sentence", text: "No change to save.")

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

  # This browser is in US English, so a time field of its own would show AM and PM.
  test "S43 24-hour clock: a stop time, typed", %{conn: conn} do
    start()
    conn = manage(conn)
    before = places(conn)

    conn
    |> refute_has("input[type=time]")
    |> in_panel(&fill_in(&1, "Time", with: "2:30 PM"))
    |> assert_has("#sentence", text: "Type the time on a 24-hour clock, such as 14:30.")
    |> assert_nothing_moved(before)
    |> assert_has("#save[disabled]")
    |> assert_has("#until-time", value: "2:30 PM")
    |> assert_nothing_moved(before)
    |> screenshot("s43_stop_time_mistake.png")
    |> in_panel(&fill_in(&1, "Time", with: "1300"))
    |> assert_has("#sentence", text: "It will stop today at 13:00. No change to save.")
    |> in_panel(&fill_in(&1, "Time", with: "14:30"))
    |> assert_has("#sentence", text: "It will stop today at 14:30.")
    |> screenshot("s43_stop_time.png")
    |> save()
    |> assert_has("#{@row} [data-role=stop]", text: "today at 14:30")

    assert open_run("i-1").stop_at == utc("19:30")
  end

  test "S73 save beside stop: lit only when there is something to save", %{conn: conn} do
    schedule("i-1", cron: "0 10 * * *", timezone: "America/New_York")
    start(%{minutes: 60})

    conn =
      conn
      |> manage()
      |> assert_has("#save[disabled]", text: "Save", exact: true)
      |> assert_has("#stop-now.btn-error:enabled")

    # Side by side, last in the panel, with a clear gap between them.
    %{"save" => [x, y, width, height], "stop-now" => [stop_x, stop_y, _width, stop_height]} =
      before = places(conn)

    assert {y, height} == {stop_y, stop_height}
    assert stop_x - (x + width) >= 30
    assert before |> Map.delete("more-about") |> Enum.all?(fn {_id, [_, top | _]} -> top <= y end)

    conn =
      conn
      |> choice("Keep on")
      |> assert_has("#save:enabled")
      |> choice("Follow the schedule")
      |> assert_has("#save:enabled")
      |> choice("Until a time")
      |> assert_has("#save[disabled]")
      |> in_panel(&click_button(&1, "More hours"))
      |> assert_has("#save:enabled")
      |> assert_nothing_moved(before)
      |> screenshot("s73_lit.png")
      |> in_panel(&fill_in(&1, "Time", with: "09:00"))
      |> assert_has("#save[disabled]")
      |> assert_nothing_moved(before)
      |> screenshot("s73_passed.png")
      |> in_panel(&click_button(&1, "Stop now"))
      |> assert_has("dialog[open]", text: "Stop i-1 now?")
      |> assert_clear_of_stop_now()
      |> within("dialog[open]", &click_button(&1, "Cancel"))

    # Off, there is nothing to stop, and a start needs no change.
    Scheduling.stop_run!(seen("i-1").id, actor: user())

    conn
    |> manage()
    |> assert_has("#stop-now[disabled]")
    |> assert_has("#save:enabled", text: "Turn on for 3 hours")
    |> in_panel(&fill_in(&1, "Day", with: "2026-01-04"))
    |> assert_has("#save[disabled]", text: "Turn on", exact: true)
    |> assert_has("#sentence", text: "That time has passed. Choose a later time.")
  end

  test "S74 take time off: from add, through none, to subtract", %{conn: conn} do
    start()
    conn = conn |> manage() |> choice("Add hours")
    before = places(conn)

    conn =
      conn
      |> assert_has("#sentence", text: "It will stop today at 14:00.")
      |> in_panel(&click_button(&1, "Fewer hours"))
      |> assert_has("#choices", text: "0 hours")
      |> assert_has("#sentence", text: "today at 13:00. No change to save.")
      |> assert_has("#save[disabled]")
      |> in_panel(&click_button(&1, "Fewer hours"))
      |> assert_has("#choices", text: "Subtract hours")
      |> assert_has("#sentence", text: "It will stop today at 12:00.")
      |> in_panel(&click_button(&1, "Fewer hours"))
      |> assert_has("#sentence", text: "It will stop today at 11:00.")
      |> assert_nothing_moved(before)
      |> screenshot("s74_subtract.png")
      |> in_panel(&click_button(&1, "Fewer hours"))
      |> assert_has("#sentence", text: "That time has passed.")
      |> assert_has("#save[disabled]")
      |> in_panel(&click_button(&1, "More hours"))
      |> save()
      |> assert_has("#outcome", text: "It will stop today at 11:00.")

    assert open_run("i-1").stop_at == utc("16:00")

    # Someone else keeps it on, and then there is nothing to subtract from.
    conn =
      conn
      |> go_back()
      |> in_panel(&click_button(&1, "Fewer hours"))
      |> in_panel(&click_button(&1, "Fewer hours"))
      |> assert_has("#choices", text: "Subtract hours")

    Scheduling.set_stop_time!(seen("i-1").id, %{stop_mode: :indefinite}, actor: user())

    conn
    |> assert_has("#sentence", text: "It has no stop time to subtract from.")
    |> assert_has("#save[disabled]")
    |> screenshot("s74_nothing_to_subtract_from.png")
    |> in_panel(&click_button(&1, "More hours"))
    |> in_panel(&click_button(&1, "More hours"))
    |> assert_has("#choices", text: "Add hours")
    |> assert_has("#sentence", text: "It will stop today at 11:00.")
    |> in_panel(&click_button(&1, "Fewer hours"))
    |> assert_has("#sentence", text: "It will stop today at 11:00.")
  end

  test "S74 take time off: what is chosen while it stops isn't kept for a start", %{conn: conn} do
    start()

    conn =
      conn
      |> manage()
      |> in_panel(&click_button(&1, "Fewer hours"))
      |> in_panel(&click_button(&1, "Fewer hours"))
      |> assert_has("#choices", text: "Subtract hours")

    FakeProvider.hold(:stop)

    conn =
      conn
      |> in_panel(&click_button(&1, "Stop now"))
      |> within("dialog[open]", &click_button(&1, "Stop i-1"))
      |> assert_has("#sentence", text: "One moment.")
      |> in_panel(&click_button(&1, "Fewer hours"))
      |> assert_has("#choices", text: "2 hours")

    FakeProvider.release()

    conn
    |> go_back()
    |> assert_has("#save:enabled", text: "Turn on for 3 hours")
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
    |> assert_has("#sentence",
      text: "That time has passed. Choose a later time, or use Stop now."
    )
    |> assert_has("#save[disabled]")
    |> assert_has("#stop-now:enabled")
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

    conn =
      conn |> go_back() |> choice("Add hours") |> assert_has("#sentence", text: "today at 15:00")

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
      |> assert_has("#save[disabled]")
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
      |> go_back()
      |> assert_has("#manage", text: "Every day, 09:00 to 12:00")

    FakeClock.set(~U[2026-01-06 12:45:00Z])
    Tick.run()
    assert [%{target: {:channel, "ops"}, message: message}] = FakeNotifier.messages()
    assert message.title == "i-1 stops at 13:00 today (Dublin time)"
    assert {"Add time to i-1", link} = message.link

    conn
    |> open(URI.parse(link).path)
    |> assert_has("h1", text: "i-1")
    |> assert_has("#sentence", text: "No change to save.")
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
    |> assert_has("#notice", text: "No Slack alert for this stop:")
    |> assert_has("#notice", text: "Contact support.")
    |> assert_has("#notice", text: "invalid_auth")
    |> assert_nothing_moved(before)
    |> screenshot("s19_slack_down.png")
  end

  test "S92 the channels: the instance shows which one wasn't told", %{conn: conn} do
    put_setting(:default_slack_channel, "alerts")
    start()
    conn = manage(conn)
    before = places(conn)
    FakeNotifier.fail("Slack: channel_not_found", &(&1 == {:channel, "ops"}))
    tick_until("17:46")

    conn
    |> assert_has("#notice",
      text:
        "Only one of two Slack channels got the alert for this stop: " <>
          "Slack: channel_not_found (ops). Contact support."
    )
    |> assert_nothing_moved(before)
    |> screenshot("s92_one_channel.png")
  end

  # The tag is found by a poll while the page is open.
  defp tag_it_and_compare(conn) do
    test = self()

    where =
      "[...document.querySelectorAll('main button, main input')].map(e => e.getBoundingClientRect().top)"

    conn = evaluate(conn, where, &send(test, {:before, &1}))
    cloud_instance("i-loud", state: :running, tags: %{"scheduler_silent" => "yes"})
    CloudScheduler.Inventory.Poller.poll_all()
    conn = conn |> assert_has("#silenced") |> evaluate(where, &send(test, {:after, &1}))
    assert_received {:before, before}
    assert_received {:after, ^before}
    conn
  end

  test "S96 a silent instance: its page says so", %{conn: conn} do
    put_setting(:silence_tag_key, "scheduler_silent")
    words = "No alerts go to Slack channels, because of its tag scheduler_silent."
    cloud_instance("i-loud", state: :running)
    cloud_instance("i-silent", state: :running, tags: %{"scheduler_silent" => "true"})
    CloudScheduler.Inventory.Poller.poll_all()

    conn
    |> visit("/instances/#{seen("i-silent").id}")
    |> assert_has("#silenced", text: words)
    |> screenshot("s96_silent.png")
    |> visit("/instances/#{seen("i-loud").id}")
    |> refute_has("#silenced")
    |> tag_it_and_compare()
  end

  @bell "[role=img][title='Slack channel alerts are silenced by its tag'][aria-label='Slack channel alerts are silenced by its tag']"

  for {size, width} <- [{"wide", 1600}, {"panel", 1280}, {"tablet", 800}, {"phone", 400}] do
    @tag browser_context_opts: [
           viewport: %{width: width, height: 1000},
           extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
         ]
    test "S98 the silent mark: in the list, without moving anything, #{size}", %{conn: conn} do
      put_setting(:silence_tag_key, "scheduler_silent")
      long = "a-long-name-for-an-instance-of-the-reporting-team-in-production"
      silent = &%{"Name" => &1, "scheduler_silent" => &2}
      cloud_instance("i-loud", state: :running)
      cloud_instance("i-long", state: :running, tags: %{"Name" => long})
      cloud_instance("i-silent", state: :running, tags: silent.("reports", "true"))
      cloud_instance("i-false", state: :running, tags: silent.("web", "false"))
      CloudScheduler.Inventory.Poller.poll_all()

      conn =
        conn
        |> visit("/")
        |> assert_has("[data-phx-main].phx-connected")
        |> assert_has("[data-instance=i-silent] #{@bell}")
        |> assert_has("#instances #{@bell}", count: 1)

      where =
        "[...document.querySelectorAll('#instances li, #instances [data-part], #instances a')]" <>
          ".map(e => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height] })"

      test = self()
      conn = evaluate(conn, where, &send(test, {:before, &1}))

      cloud_instance("i-loud", state: :running, tags: silent.("i-loud", "yes"))
      cloud_instance("i-long", state: :running, tags: silent.(long, "true"))
      CloudScheduler.Inventory.Poller.poll_all()

      conn
      |> assert_has("#instances #{@bell}", count: 3)
      |> evaluate(where, &send(test, {:after, &1}))
      |> screenshot("s98_list_#{unquote(size)}.png")

      assert_received {:before, before}
      assert_received {:after, ^before}
    end
  end

  @tag browser_context_opts: [
         viewport: %{width: 1400, height: 1000},
         extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
       ]
  test "S98 the silent mark: in the panel, and it follows the setting", %{conn: conn} do
    for name <- CloudScheduler.Configuration.names(),
        do: put_setting(name, Application.fetch_env!(:cloud_scheduler, name))

    put_setting(:account_admin_emails, ["sam@example.com"])
    # It nearly fills its line in the panel, where the bell comes last.
    name = "reports-for-the-finance-team-1"
    tags = %{"Name" => name, "scheduler_silent" => "true"}
    cloud_instance("i-long", state: :running, tags: tags)
    CloudScheduler.Inventory.Poller.poll_all()
    id = seen("i-long").id

    conn =
      conn
      |> visit("/?manage=#{id}")
      |> assert_has("#manage h2")
      |> assert_has("[data-phx-main].phx-connected")
      |> refute_has(@bell)

    where =
      "[...document.querySelectorAll('#instances [data-part], #manage h2, #manage button, #manage input')]" <>
        ".map(e => { const r = e.getBoundingClientRect(); return [r.x, r.y, r.width, r.height] })"

    test = self()

    boxes = fn conn ->
      evaluate(conn, where, &send(test, {:boxes, &1}))
      assert_received {:boxes, boxes}
      boxes
    end

    before = boxes.(conn)
    set = &(:ok = CloudScheduler.Configuration.change(%{silence_tag_key: &1}, user()))
    set.("scheduler_silent")

    conn =
      conn
      |> assert_has("#manage #{@bell}")
      |> assert_has("#instances #{@bell}")
      |> screenshot("s98_panel.png")

    assert boxes.(conn) == before
    set.("")
    conn = refute_has(conn, @bell)
    assert boxes.(conn) == before

    # The page of one instance, also of one without controls. A phone has no panel.
    set.("scheduler_silent")
    conn = conn |> visit("/instances/#{id}") |> assert_has("#manage #{@bell}")
    [account] = CloudScheduler.Inventory.list_accounts!()
    CloudScheduler.Inventory.set_account_status!(account, :off)
    conn = conn |> visit("/instances/#{id}") |> assert_has("h1") |> refute_has("#manage")
    conn = assert_has(conn, @bell)
    account |> Map.put(:status, :off) |> CloudScheduler.Inventory.set_account_status!(:on)

    # Without Slack there is nothing to silence.
    put_setting(:slack_bot_token, nil)

    conn
    |> visit("/?manage=#{id}")
    |> assert_has("#manage h2")
    |> refute_has(@bell)
    |> refute_has("#silenced")
  end

  test "S19 Slack down: and that whoever holds the lock wasn't told", %{conn: conn} do
    start()
    tick_until("15:01")
    Inventory.lock_instance!(seen("i-1").id, actor: user())
    conn = manage(conn)
    before = places(conn)
    FakeNotifier.fail("sam@example.com isn't on Slack", &match?({:user, _}, &1))
    tick_until("17:46")

    conn =
      conn
      |> assert_has("#notice", text: "No direct message to sam@example.com about this stop:")
      |> assert_has("#notice", text: "isn't on Slack. They can check their Account page.")
      |> refute_has("#notice", text: "No Slack alert")
      |> assert_nothing_moved(before)

    # And then the channel can't be told either.
    FakeNotifier.fail("no")
    admin = user("boss@example.com")
    put_setting(:account_admin_emails, [admin.email])
    Scheduling.extend_run!(seen("i-1").id, 30, %{override_lock: true}, actor: admin)
    tick_until("18:16")

    conn
    |> assert_has("#notice", text: "No Slack alert for this stop:")
    |> assert_has("#notice", text: "No direct message to sam@example.com")
    |> screenshot("s19_nobody_told.png")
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
