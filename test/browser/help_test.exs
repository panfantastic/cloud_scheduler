defmodule CloudSchedulerWeb.Browser.HelpTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Inventory, Tick}

  @moduletag browser_context_opts: [
               timezone_id: "Europe/London",
               viewport: %{width: 1360, height: 1000},
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  setup do
    put_setting(:account_admin_emails, ["sam@example.com"])
    account(specific_slack_channel: "ops")
    at("10:00")
    cloud_instance("i-1", state: :running, tags: %{"Name" => "db-1"})
    Tick.start()
    :ok
  end

  defp js(conn, script) do
    test = self()
    evaluate(conn, script, &send(test, {:js, &1}))
    assert_receive {:js, result}
    result
  end

  defp panel(conn) do
    conn |> visit("/?manage=#{seen("i-1").id}") |> assert_has("[data-phx-main].phx-connected")
  end

  defp open(conn, id), do: click(conn, "##{id} [data-help]")

  defp focused(conn), do: js(conn, "document.activeElement.getAttribute('aria-label')")

  test "S80 help: opens over the page beside the panel, and plays the guide once", %{conn: conn} do
    places =
      "JSON.stringify([...document.querySelectorAll('main button')].filter(el => !el.closest('.help-box')).map(el => { const {x, y} = el.getBoundingClientRect(); return [x, y] }))"

    conn = panel(conn)
    before = js(conn, places)

    conn =
      conn
      |> refute_has(".help-box")
      |> open("help-lock")
      |> assert_has("#help-lock-box[data-at='1']", text: "Lock an instance")
      |> assert_has("#help-lock-box", text: "Press Lock. Only you or an admin can change it.")
      |> assert_has("#help-lock-box [data-play]", text: "Playing")
      |> screenshot("s80_lock_step_1.png")

    assert js(conn, places) == before

    assert js(
             conn,
             "document.querySelector('#help-lock-box').getBoundingClientRect().right < " <>
               "document.querySelector('#manage').getBoundingClientRect().left"
           )

    # The page hears news while it plays.
    Inventory.broadcast_change()

    conn =
      conn
      |> assert_has("#help-lock-box[data-at='2']", timeout: 5000)
      |> screenshot("s80_lock_step_2.png")
      |> assert_has("#help-lock-box[data-at='3']", timeout: 5000)
      |> assert_has("#help-lock-box[data-at='end']", timeout: 5000)
      |> assert_has("#help-lock-box [data-play]", text: "Play again")
      |> click("#help-lock-box [data-play]")
      |> assert_has("#help-lock-box[data-at='1']")
      |> click("#help-lock-box [data-close]")
      |> refute_has("#help-lock-box")

    assert focused(conn) == "Help: the lock"
    # It was only a picture.
    assert Inventory.get_instance!(seen("i-1").id).locked_by_id == nil
  end

  test "S80 help: one at a time, and Escape or a press outside closes it", %{conn: conn} do
    conn =
      conn
      |> panel()
      |> open("help-choices")
      |> assert_has("#help-choices-box", text: "Nothing changes until you do.")
      |> refute_has("#help-choices-box [data-play]")
      |> press("#help-choices-box [data-close]", "Escape")
      |> refute_has("#help-choices-box")

    assert focused(conn) == "Help: these choices"

    conn
    |> open("help-follow")
    |> assert_has("#help-follow-box")
    |> screenshot("s80_follow.png")
    |> click("h1")
    |> refute_has("#help-follow-box")
    |> refute_has("#choice-follow:checked")
  end

  test "S80 help: works on an instance that someone else has locked", %{conn: conn} do
    put_setting(:account_admin_emails, [])
    Inventory.lock_instance!(seen("i-1").id, actor: user("priya@example.com"))
    conn = conn |> panel() |> assert_has("#choices fieldset[disabled]")

    for id <- ["help-lock", "help-subscribe", "help-choices", "help-follow"] do
      conn |> open(id) |> assert_has("##{id}-box") |> click("##{id}-box [data-close]")
    end
  end

  test "S80 help: the schedule window explains itself and cron lines", %{conn: conn} do
    conn =
      conn
      |> panel()
      |> click("#edit-schedules")
      |> open("help-schedule")
      |> assert_has("#help-schedule-box[data-at='1']", text: "Choose the days.")
      |> assert_has("#help-schedule-box", text: "The cron line is filled in for you")
      |> assert_has("#help-schedule-box[data-at='2']", timeout: 5000)
      |> assert_has("#help-schedule-box[data-at='3']", timeout: 5000)
      |> screenshot("s80_schedule_step_3.png")
      |> assert_has("#help-schedule-box[data-at='end']", timeout: 5000)
      |> press("#help-schedule-box [data-play]", "Escape")
      |> refute_has("#help-schedule-box")
      # The window it is in stays open.
      |> assert_has("#schedule-form")
      |> open("help-cron")
      |> assert_has("#help-cron-box", text: "A * means every.")
      |> assert_has("#help-cron-box", text: "Weekdays at 09:00")
      |> refute_has("#help-cron-box [data-play]")
      |> screenshot("s80_cron.png")
      |> press("#help-cron-box [data-close]", "Escape")

    assert_has(conn, "#schedule-form")
    assert focused(conn) == "Help: the cron line"
  end

  test "S80 help: what it says about cron lines is true" do
    for {line, times} <- [
          {"0 9 * * 1-5", ["2026-01-05 09:00", "2026-01-06 09:00"]},
          {"0 9 * * 1,3", ["2026-01-05 09:00", "2026-01-07 09:00"]},
          {"30 8 1 * *", ["2026-02-01 08:30", "2026-03-01 08:30"]}
        ] do
      schedule = %{cron: line, timezone: "Etc/UTC", start_at: nil}
      first = CloudScheduler.Scheduling.Occurrence.next(schedule, utc("08:00"))
      second = CloudScheduler.Scheduling.Occurrence.next(schedule, first)
      assert for(at <- [first, second], do: Calendar.strftime(at, "%Y-%m-%d %H:%M")) == times
    end
  end

  @tag browser_context_opts: [
         reduced_motion: "reduce",
         viewport: %{width: 1360, height: 1000},
         extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
       ]
  test "S80 help: with less movement asked for, each press shows the next picture", ctx do
    conn =
      ctx.conn
      |> panel()
      |> open("help-lock")
      |> assert_has("#help-lock-box[data-at='start'] [data-play]", text: "Show me")

    Process.sleep(3500)

    conn
    |> assert_has("#help-lock-box[data-at='start']")
    |> click("#help-lock-box [data-play]")
    |> assert_has("#help-lock-box[data-at='1'] [data-play]", text: "Next step")
    |> click("#help-lock-box [data-play]")
    |> click("#help-lock-box [data-play]")
    |> assert_has("#help-lock-box[data-at='3'] [data-play]", text: "Start again")
    |> screenshot("s80_still.png")
  end

  test "S80 help: on the settings of the list, and on accounts", %{conn: conn} do
    for {path, ids} <- [
          {"/settings/list", ["help-groups", "help-search"]},
          {"/accounts/new", ["help-role", "help-queue"]},
          {"/me", ["help-member-id"]}
        ] do
      conn = conn |> visit(path) |> assert_has("[data-phx-main].phx-connected")

      for id <- ids,
          do: conn |> open(id) |> assert_has("##{id}-box") |> screenshot("s80_#{id}.png")
    end
  end
end
