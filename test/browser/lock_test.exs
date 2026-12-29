defmodule CloudSchedulerWeb.Browser.LockTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{FakeProvider, Scheduling, Tick}

  @moduletag :capture_log
  @moduletag browser_context_opts: [
               timezone_id: "Europe/London",
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  setup do
    put_setting(:account_admin_emails, [])
    account()
    at("15:00")
    cloud_instance("i-1", state: :running)
    cloud_instance("i-2", state: :running)
    cloud_instance("i-off")
    Tick.start()
    schedule("i-1", cron: "0 14 * * *")
    {:ok, id: seen("i-1").id}
  end

  defp lock_as(id, email), do: Scheduling.lock_instance!(id, actor: user(email))
  defp locked_by(id), do: Scheduling.get_open_run!(id, load: :locked_by_email).locked_by_email

  defp manage(conn, id \\ "i-1") do
    conn
    |> visit("/")
    |> assert_has("[data-phx-main].phx-connected")
    |> click_link("Manage #{id}")
    |> assert_has("#manage #lock-box")
  end

  # Every row, and every control in the panel but the lock's own button.
  defp places(conn) do
    test = self()

    evaluate(
      conn,
      """
      [...document.querySelectorAll("[data-instance], [data-instance] a, #manage button, #manage input, #manage a:not(#edit-schedules), #lock-box")]
        .filter(el => !el.closest("dialog") && !["lock", "unlock"].includes(el.id))
        .map(el => el.getBoundingClientRect())
        .map(r => [r.x, r.y, r.width, r.height].map(Math.round))
      """,
      &send(test, {:places, &1})
    )

    assert_receive {:places, places}
    assert length(places) > 15
    places
  end

  test "S64 a lock: one's own, set and ended in the panel, moves nothing", %{conn: conn, id: id} do
    conn =
      conn
      |> manage()
      |> assert_has("#lock-title", text: "Not locked")
      |> refute_has("[data-role=lock]")

    before = places(conn)

    conn =
      conn
      |> click_button("#lock", "Lock")
      |> assert_has("#lock-title", text: "Locked by you")
      |> assert_has("#lock-box", text: "Only you or an admin can change it.")
      |> assert_has("[data-instance='i-1'] [data-role=lock]", text: "You")
      |> assert_has("#stop-now:not([disabled])")
      |> screenshot("s64_own.png")

    assert places(conn) == before
    assert locked_by(id) == "sam@example.com"

    conn =
      conn
      |> click_button("Unlock")
      |> assert_has("#lock-title", text: "Not locked")
      |> refute_has("[data-role=lock]")

    assert places(conn) == before
    assert locked_by(id) == nil

    conn
    |> click_link("Manage i-off")
    |> assert_has("#lock[disabled]")
    |> assert_has("#lock-box", text: "You can lock it once it is running.")
  end

  test "S64 a lock: someone else's turns the controls off, where they are", %{conn: conn, id: id} do
    conn = manage(conn)
    before = places(conn)
    lock_as(id, "priya@example.com")

    conn =
      conn
      |> assert_has("#lock-title", text: "Locked by priya@example.com")
      |> assert_has("[data-instance='i-1'] [data-role=lock]", text: "priya")
      |> refute_has("#lock")
      |> refute_has("#unlock")
      |> assert_has("#stop-now[disabled]")
      |> assert_has("#save[disabled]")
      |> assert_has("#edit-schedules", text: "View")
      |> assert_has("#choices fieldset[disabled]")
      |> screenshot("s64_someone_elses.png")

    assert places(conn) == before

    # Its schedules can be read, and not changed.
    conn
    |> click_link("#edit-schedules", "View")
    |> assert_has("#schedules", text: "0 14 * * *")
    |> assert_has("#schedules", text: "priya@example.com has locked this instance")
    |> refute_has("#schedules a", text: "Edit")
    |> refute_has("#add-schedule")
    |> screenshot("s64_view_schedules.png")
    # The address of the editor still opens it, and it can't save either.
    |> visit("/instances/#{id}?schedule=new")
    |> assert_has("#schedule-sentence", text: "priya@example.com has locked this instance")
    |> assert_has("#save-schedule[disabled]")
  end

  test "S64 a lock: someone else's takes neither what was chosen nor the focus", ctx do
    conn =
      ctx.conn
      |> manage()
      |> click_button("#lock", "Lock")
      |> assert_has("#unlock:focus")
      |> click_button("Unlock")
      |> assert_has("#lock:focus")
      |> fill_in("#until-time", "Time", with: "19:30")
      |> assert_has("#sentence", text: "19:30")
      |> click("#until-time-open")
      |> assert_has("#until-time-picker:popover-open")

    lock_as(ctx.id, "priya@example.com")

    conn =
      conn
      |> assert_has("#save[disabled]")
      |> press("#until-time-picker [data-part=hour]", "ArrowDown")
      |> refute_has("#until-time-picker:popover-open")
      |> assert_has("#until-time", value: "19:30")
      |> click("[name=search]")

    Scheduling.unlock_instance!(ctx.id, actor: user("priya@example.com"))

    conn
    |> assert_has("#lock")
    |> assert_has("#sentence", text: "19:30")
    |> assert_has("[name=search]:focus")
  end

  test "S64 a lock: an admin is told whose it is before anything changes", %{conn: conn, id: id} do
    put_setting(:account_admin_emails, ["sam@example.com"])
    lock_as(id, "priya@example.com")

    conn =
      conn
      |> manage()
      |> assert_has("#lock-box", text: "because you are an admin")
      |> refute_has("#unlock")
      |> click_button("More hours")
      |> click_button("Save stop time")
      |> assert_has("dialog[open]", text: "priya@example.com has locked this instance.")
      |> screenshot("s64_admin_save.png")
      |> click_button("dialog[open] button", "Cancel")

    assert open_run("i-1").power_actions == []

    conn =
      conn
      |> click_button("#save", "Save stop time")
      |> click_button("dialog[open] button", "Save stop time")
      |> assert_has("#outcome-heading", text: "Saved.")
      |> click_button("Back to the choices")
      |> click_button("Stop now")
      |> assert_has("dialog[open]", text: "priya@example.com has locked this instance.")
      |> screenshot("s64_admin_stop.png")

    assert FakeProvider.calls(:stop) == []

    conn
    |> click_button("Stop i-1")
    |> assert_has("#outcome-heading", text: "i-1 has stopped.")

    assert length(FakeProvider.calls(:stop)) == 1
  end

  test "S64 a lock: an admin is asked before a schedule changes too", %{conn: conn, id: id} do
    put_setting(:account_admin_emails, ["sam@example.com"])
    lock_as(id, "priya@example.com")

    conn
    |> visit("/instances/#{id}?schedule=new")
    |> assert_has("[data-phx-main].phx-connected")
    |> fill_in("#once-time", "Start time", with: "10:15")
    |> assert_has("#schedule-sentence", text: "10:15")
    |> click_button("Add schedule")
    |> assert_has("#ask-save-heading:focus")
    # What was typed is still there after the connection was lost.
    |> evaluate("window.liveSocket.disconnect(() => window.liveSocket.connect())")
    |> then(fn conn -> Process.sleep(1000) && conn end)
    |> assert_has("[data-phx-main].phx-connected")
    |> assert_has("#once-time", value: "10:15")
    |> click_button("Add schedule")
    |> assert_has("#ask-save-heading:focus")
    |> assert_has("dialog[open]", text: "priya@example.com has locked this instance.")
    |> screenshot("s64_admin_schedule.png")
    |> click_button("dialog[open] button", "Save schedule")
    |> assert_has("#said", text: "Added.")

    assert length(Scheduling.list_schedules!(id)) == 2
  end

  test "S64 a lock: set while an admin was choosing, so nothing is changed unasked", ctx do
    put_setting(:account_admin_emails, ["sam@example.com"])
    conn = ctx.conn |> manage() |> click_button("Stop now")
    lock_as(ctx.id, "priya@example.com")

    # The open question changes along with it.
    conn
    |> assert_has("dialog[open]", text: "priya@example.com has locked this instance.")
    |> click_button("Stop i-1")
    |> assert_has("#outcome-heading", text: "i-1 has stopped.")
  end
end
