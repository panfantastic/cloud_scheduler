defmodule CloudSchedulerWeb.Browser.LockTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{FakeClock, FakeProvider, Inventory, Scheduling, Tick}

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

  defp lock_as(id, email), do: Inventory.lock_instance!(id, actor: user(email))
  defp locked_by(id), do: Inventory.get_instance!(id, load: :locked_by_email).locked_by_email

  defp manage(conn, id \\ "i-1") do
    conn
    |> visit("/")
    |> assert_has("[data-phx-main].phx-connected")
    |> click_link("Manage #{id}")
    |> assert_has("#manage #lock-box")
  end

  # Every row, and every control in the panel but the buttons of the lock and of a subscription.
  defp places(conn) do
    test = self()

    evaluate(
      conn,
      """
      [...document.querySelectorAll("[data-instance], [data-instance] a, #manage button, #manage input, #manage a:not(#edit-schedules), #lock-box, #subscribe-box")]
        .filter(el => !el.closest("dialog") && !["lock", "unlock", "subscribe", "unsubscribe"].includes(el.id))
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

  test "S99 one's own lock: it promises a direct message, also for a stop that is near",
       %{conn: conn, id: id} do
    conn = manage(conn)
    before = places(conn)

    conn =
      conn
      |> click_button("#lock", "Lock")
      |> assert_has("#subscribe-title", text: "Subscribed", exact: true)
      |> assert_has("#subscribe-box", text: "Your lock includes the direct message.")

    # Nearer than the 15 minutes at which the channel is told.
    near = DateTime.shift(FakeClock.now(), minute: 5)
    Scheduling.set_stop_time!(id, %{stop_at: near}, actor: user())

    conn
    |> assert_has("#notice, #manage", text: "Stops")
    |> assert_has("#subscribe-box", text: "Your lock includes the direct message.")

    assert places(conn) == before
  end

  test "S64 a lock: someone else's turns the controls off, where they are", %{conn: conn, id: id} do
    conn = manage(conn)
    before = places(conn)
    lock_as(id, "priya@example.com")

    conn =
      conn
      |> assert_has("#lock-title[title='Locked by priya@example.com']", text: "Locked by Priya")
      |> assert_has("[data-instance='i-1'] [data-role=lock]", text: "priya")
      |> refute_has("#lock")
      |> refute_has("#unlock")
      |> assert_has("#unlock-on-stop[disabled]")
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

    Inventory.unlock_instance!(ctx.id, actor: user("priya@example.com"))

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
      |> click_button("More hours")
      |> click_button("Save")
      |> assert_has("dialog[open]", text: "priya@example.com has locked this instance.")
      |> screenshot("s64_admin_save.png")
      |> click_button("dialog[open] button", "Cancel")

    assert open_run("i-1").power_actions == []

    conn =
      conn
      |> click_button("#save", "Save")
      |> click_button("dialog[open] button", "Save")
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

  test "S71 unlock when it stops: ticked at first, and changing it moves nothing", ctx do
    conn = manage(ctx.conn)
    before = places(conn)

    conn =
      conn
      |> assert_has("#unlock-on-stop[disabled][aria-checked=true]")
      |> click_button("#lock", "Lock")
      |> assert_has("#unlock-on-stop[aria-checked=true]:not([disabled])")
      |> assert_has("#lock-box label", text: "Unlock when it stops")

    assert places(conn) == before
    conn = conn |> click("#lock-box label") |> assert_has("#unlock-on-stop[aria-checked=false]")
    assert places(conn) == before
    refute seen("i-1").unlock_on_stop

    # Still there, and still theirs, when it is off.
    conn =
      conn
      |> assert_has("#unlock-on-stop:focus")
      |> click_button("Stop now")
      |> click_button("Stop i-1")
      |> assert_has("#outcome-heading", text: "i-1 has stopped.")
      |> assert_has("#lock-title", text: "Locked by you")
      |> assert_has("[data-instance='i-1'] [data-role=lock]", text: "You")
      |> screenshot("s71_kept.png")

    # Then the lock can only be ended, because an instance that is off can't be locked.
    conn
    |> click_button("Unlock")
    |> assert_has("#lock[disabled]")
    |> assert_has("#lock-box:focus")
    |> assert_has("#unlock-on-stop[disabled][aria-checked=true]")

    assert locked_by(ctx.id) == nil
  end

  test "S71 unlock when it stops: left ticked, the page shows the lock end", ctx do
    ctx.conn
    |> manage()
    |> click_button("#lock", "Lock")
    |> assert_has("#lock-title", text: "Locked by you")
    |> click_button("Stop now")
    |> click_button("Stop i-1")
    |> assert_has("#outcome-heading", text: "i-1 has stopped.")
    |> assert_has("#lock-title", text: "Not locked")
    |> refute_has("[data-role=lock]")
  end

  test "S71 unlock when it stops: a stopped instance that someone keeps locked", ctx do
    lock_as(ctx.id, "priya@example.com")
    Inventory.set_unlock_on_stop!(ctx.id, false, actor: user("priya@example.com"))
    FakeProvider.change_instance("i-1", state: :stopped)
    CloudScheduler.Inventory.Poller.poll_all()

    ctx.conn
    |> manage()
    |> assert_has("#lock-title[title='Locked by priya@example.com']", text: "Locked by Priya")
    |> assert_has("#unlock-on-stop[disabled][aria-checked=false]")
    |> assert_has("#save[disabled]", text: "Turn on")
    |> screenshot("s71_someone_elses.png")

    # An admin can start it, after a question.
    put_setting(:account_admin_emails, ["sam@example.com"])

    ctx.conn
    |> manage()
    |> click_button("#save", "Turn on for 3 hours")
    |> assert_has("dialog[open] h2", text: "Turn on i-1 anyway?")
    |> assert_has("dialog[open]", text: "priya@example.com has locked this instance.")
    |> screenshot("s71_admin_start.png")
    |> click_button("dialog[open] button", "Turn on for 3 hours")
    |> assert_has("#outcome-heading", text: "i-1 is on.")

    assert locked_by(ctx.id) == "priya@example.com"
  end

  test "S71 unlock when it stops: an admin ends someone else's lock after a question", ctx do
    put_setting(:account_admin_emails, ["sam@example.com"])
    lock_as(ctx.id, "priya@example.com")
    conn = manage(ctx.conn)
    before = places(conn)

    conn =
      conn
      |> click("#unlock-on-stop")
      |> assert_has("#unlock-on-stop[aria-checked=false]")
      |> click_button("#unlock", "Unlock")
      |> assert_has("dialog[open] h2", text: "Unlock i-1?")
      |> assert_has("dialog[open]", text: "priya@example.com has locked this instance.")
      |> screenshot("s71_admin_unlock.png")
      |> click_button("dialog[open] button", "Cancel")
      |> refute_has("dialog[open]")

    assert locked_by(ctx.id) == "priya@example.com"

    conn =
      conn
      |> click_button("#unlock", "Unlock")
      |> click_button("dialog[open] button", "Unlock i-1")
      |> assert_has("#lock-title", text: "Not locked")
      |> assert_has("#lock:focus")

    assert places(conn) == before
    assert locked_by(ctx.id) == nil
  end

  test "S71 unlock when it stops: the lock ends while an admin is being asked", ctx do
    put_setting(:account_admin_emails, ["sam@example.com"])
    lock_as(ctx.id, "priya@example.com")
    Inventory.set_unlock_on_stop!(ctx.id, false, actor: user("priya@example.com"))

    conn =
      ctx.conn
      |> manage()
      |> click_button("#unlock", "Unlock")
      |> assert_has("dialog[open]", text: "anyone can change or stop it")

    FakeProvider.change_instance("i-1", state: :stopped)
    CloudScheduler.Inventory.Poller.poll_all()
    conn = assert_has(conn, "dialog[open]", text: "anyone can start it")
    Inventory.unlock_instance!(ctx.id, actor: user("priya@example.com"))

    conn
    |> assert_has("#lock-title", text: "Not locked")
    |> click_button("dialog[open] button", "Cancel")
    |> assert_has("#lock-box:focus")
  end

  @tag browser_context_opts: [
         viewport: %{width: 390, height: 800},
         extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
       ]
  test "S71 unlock when it stops: on a narrow screen both rows have room for it all", ctx do
    put_setting(:account_admin_emails, ["sam@example.com"])
    test = self()

    fits = fn conn ->
      evaluate(
        conn,
        "(boxes => [Math.max(...boxes.map(box => box.scrollHeight - box.clientHeight)), document.documentElement.scrollWidth - innerWidth, boxes[0].offsetHeight + boxes[1].offsetHeight])(['#lock-box', '#subscribe-box'].map(id => document.querySelector(id)))",
        &send(test, {:room, &1})
      )

      assert_receive {:room, [0, sideways, height]}
      assert sideways <= 0
      height
    end

    conn =
      ctx.conn
      |> visit("/instances/#{ctx.id}")
      |> assert_has("[data-phx-main].phx-connected")
      |> assert_has("#lock-title", text: "Not locked")

    height = fits.(conn)
    conn = conn |> click_button("#lock", "Lock") |> assert_has("#lock-title", text: "by you")
    assert fits.(conn) == height
    Inventory.unlock_instance!(ctx.id, actor: user("sam@example.com"))
    lock_as(ctx.id, "bartholomew.featherstone@example.com")

    conn =
      conn
      |> assert_has("#lock-title", text: "Locked by Bartholomew Featherstone")
      |> screenshot("s71_narrow.png")

    assert fits.(conn) == height
  end
end
