defmodule CloudSchedulerWeb.Browser.ListSettingsTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Configuration, Settings, Tick}
  alias CloudScheduler.Inventory.ListLayout

  @moduletag :capture_log

  setup do
    put_setting(:list_layout, nil)
    put_setting(:account_admin_emails, ["sam@example.com", "kim@example.com"])
    account()
    at("15:00")
    machine("web-1", :running, %{"environment" => "prod", "client" => "acme", "owner" => "Ann"})
    machine("web-10", :running, %{"environment" => "prod", "client" => "acme"})
    machine("web-2", :stopped, %{"environment" => "prod", "client" => "acme", "team" => "red"})
    machine("db-1", :running, %{"environment" => "prod", "client" => "globex"})
    machine("build-1", :stopped, %{"environment" => "dev"})
    machine("hidden", :stopped, %{"InstanceScheduler" => nil, "aws:stack" => "x"})
    Tick.start()
  end

  defp machine(name, state, tags),
    do: cloud_instance("i-#{name}", state: state, tags: Map.put(tags, "Name", name))

  defp open(conn) do
    conn |> visit("/settings/list") |> assert_has("[data-phx-main].phx-connected")
  end

  defp js(conn, script) do
    test = self()
    evaluate(conn, script, &send(test, {:js, &1}))
    assert_receive {:js, answer}
    answer
  end

  defp names(conn),
    do:
      js(
        conn,
        "[...document.querySelectorAll('#preview [data-preview]')].map(el => el.dataset.preview)"
      )

  defp headings(conn),
    do: js(conn, "[...document.querySelectorAll('#preview h3')].map(el => el.textContent.trim())")

  defp boxes(conn) do
    js(conn, """
    [...document.querySelectorAll("#list-settings :is(select, input, button), #preview")]
      .filter(el => el.checkVisibility())
      .map(el => el.getBoundingClientRect())
      .map(r => [r.x, r.y + scrollY, r.width, r.height].map(Math.round))
    """)
  end

  defp chosen(conn),
    do: js(conn, "[0, 1, 2].map(i => document.querySelector(`#group-${i}`).value)")

  test "S70 the list's settings: from Settings, tried in the preview, then saved", %{conn: conn} do
    conn =
      conn
      |> visit("/settings")
      |> assert_has("[data-phx-main].phx-connected")
      |> assert_has("#list-summary", text: "Grouped by environment, then client.")
      |> assert_has("#list-summary", text: "Filters: client and environment.")
      |> screenshot("s70_settings.png")
      |> within("#list-summary", &click_link(&1, "Edit"))
      |> assert_has("h1", text: "Instances list settings")
      |> assert_has("#list-message", text: "No changes to save.")
      |> screenshot("s70_as_it_is.png")

    assert headings(conn) == ["dev", "prod, acme", "prod, globex"]
    assert names(conn) == ["build-1", "web-1", "web-2", "web-10", "db-1"]
    before = boxes(conn)

    conn =
      conn
      # The tag of the second row, so the two swap.
      |> select("Group by", option: "client")
      |> assert_has("#list-message", text: "Not saved yet.")
      |> assert_has("#preview h3", text: "acme, prod")

    assert chosen(conn) == ["client", "environment", ""]

    conn =
      conn
      |> select("#group-1", "Then by", option: "No tag")
      |> assert_has("#group-2:disabled")
      |> select("Sort by", option: "Running or stopped")
      |> select("Order of the instances", option: "Stopped first")
      |> assert_has("#preview li:first-child", text: "web-2")

    assert chosen(conn) == ["client", "", ""]
    assert headings(conn) == ["acme", "globex", "No client"]
    assert names(conn) == ["web-2", "web-1", "web-10", "db-1", "build-1"]
    assert boxes(conn) == before
    assert Settings.list_layout() == %ListLayout{}

    conn =
      conn
      |> click_button("Save list settings")
      |> assert_has("#list-message", text: "Saved. Everyone now sees the list this way.")
      |> screenshot("s70_saved.png")

    assert boxes(conn) == before

    assert %{groups: [{"client", :asc}], sort: {:state, :desc}} = Settings.list_layout()

    conn
    |> click_link("Back to Settings")
    |> assert_has("#list-summary", text: "Grouped by client.")
    |> assert_has("#changes", text: "Instances list: Grouped by client.")
    |> assert_has("#changes", text: "sam@example.com")
    |> click_link("Instances")
    |> assert_has("[data-group=acme] > ul > li:first-child", text: "web-2")
  end

  test "S70 the list's settings: search and filters", %{conn: conn} do
    conn =
      conn
      |> open()
      # `Name` isn't offered, and AWS's own tags come last.
      |> assert_has("#tags tbody tr:first-child", text: "client")
      |> assert_has("#tags tbody tr:last-child", text: "aws:stack")
      |> refute_has("#tags th", text: "Name")
      |> check("Search in owner")
      |> check("Filter by team")
      |> uncheck("Filter by environment")
      |> assert_has("#preview label", text: "Team")
      |> refute_has("#preview label", text: "Environment")
      |> assert_has("#preview [placeholder='Name, ID, owner']")
      |> type("#preview [type=search]", "ann")
      |> assert_has("[data-preview]", count: 1)
      |> assert_has("[data-preview=web-1]")
      |> screenshot("s70_search.png")
      |> click_button("Save list settings")
      |> assert_has("#list-message", text: "Saved.")
      |> visit("/?tags[environment]=dev")
      |> assert_has("[data-phx-main].phx-connected")
      # That filter is gone, so it hides nothing.
      |> assert_has("[data-instance]", count: 5)
      |> refute_has("#filters label", text: "Environment")
      |> select("Team", option: "No team")
      |> refute_has("[data-instance=i-web-2]")
      |> assert_has("[data-instance]", count: 4)
      |> type("#filters [type=search]", "ann")
      |> assert_has("[data-instance]", count: 1)
      |> assert_has("[data-instance=i-web-1]")

    screenshot(conn, "s70_list.png")
  end

  test "S70 the list's settings: leaving with changes asks first", %{conn: conn} do
    conn =
      conn
      |> open()
      |> select("Group by", option: "team")
      |> assert_has("#list-message", text: "Not saved yet.")
      |> click_link("Back to Settings")
      |> assert_has("#leave-modal[open]", text: "Your changes to the list will be lost.")
      |> screenshot("s70_leave.png")
      |> click_button("Keep editing")
      |> refute_has("#leave-modal[open]")
      |> assert_has("#group-0", value: "team")
      |> click_link("Accounts")
      |> assert_has("#leave-modal[open]")
      |> click_button("Leave")
      |> assert_has("h1", text: "Accounts")

    assert Settings.list_layout() == %ListLayout{}

    conn
    |> open()
    |> select("Group by", option: "team")
    |> assert_has("#list-message", text: "Not saved yet.")
    |> click_button("Undo changes")
    |> assert_has("#list-message", text: "No changes to save.")
    |> assert_has("#group-0", value: "environment")
    |> click_link("Back to Settings")
    |> assert_has("#list-summary")
  end

  test "S70 the list's settings: a tag taken from a row with another below it", %{conn: conn} do
    conn =
      conn
      |> open()
      # As with a mouse or the keyboard, the cursor stays in the menu.
      |> evaluate("document.querySelector('#group-0').focus()")
      |> select("Group by", option: "No tag")
      |> assert_has("#preview h3:first-child", text: "acme")
      |> assert_has("#group-2:disabled")

    assert chosen(conn) == ["client", "", ""]

    conn =
      conn
      |> evaluate("document.querySelector('#group-0').focus()")
      |> click_button("Undo changes")
      |> assert_has("#list-message", text: "No changes to save.")
      |> evaluate("document.querySelector('#group-0').focus()")

    :ok =
      Configuration.change_list(%ListLayout{groups: [{"team", :asc}]}, user("kim@example.com"))

    conn = assert_has(conn, "#preview h3:first-child", text: "red")
    assert chosen(conn) == ["team", "", ""]
  end

  test "S70 the list's settings: the browser's Back asks too", %{conn: conn} do
    conn =
      conn
      |> visit("/settings")
      |> assert_has("[data-phx-main].phx-connected")
      |> within("#list-summary", &click_link(&1, "Edit"))
      |> assert_has("#list-message")
      |> select("Group by", option: "team")
      |> assert_has("#list-message", text: "Not saved yet.")
      |> evaluate("history.back()")
      |> assert_has("#leave-modal[open]")
      |> click_button("Keep editing")
      |> assert_has("#group-0", value: "team")
      |> assert_path("/settings/list")
      |> evaluate("history.back()")
      |> assert_has("#leave-modal[open]")
      |> click_button("Leave")
      |> assert_has("#list-summary")
      |> assert_path("/settings")

    screenshot(conn, "s70_back.png")
  end

  test "S70 the list's settings: a change that the app hasn't heard of asks too", ctx do
    conn = open(ctx.conn)
    evaluate(conn, "window.liveSocket.disconnect()")

    conn
    |> evaluate("""
    (() => {
      const menu = document.querySelector("#group-0")
      menu.value = "team"
      menu.dispatchEvent(new Event("input", {bubbles: true}))
    })()
    """)
    |> click_link("Back to Settings")
    |> assert_has("#leave-modal[open]")
    |> screenshot("s70_offline.png")
  end

  test "S70 the list's settings: a row stays where it is when its state changes", %{conn: conn} do
    layout = %ListLayout{groups: [], sort: {:state, :asc}}
    :ok = Configuration.change_list(layout, user())

    ids =
      "[...document.querySelectorAll('[data-instance]')].map(el => el.dataset.instance.slice(2))"

    conn = conn |> visit("/") |> assert_has("[data-phx-main].phx-connected")
    before = js(conn, ids)
    assert before == ~w(db-1 web-1 web-10 build-1 web-2)

    CloudScheduler.FakeProvider.change_instance("i-web-2", state: :running)
    event_arrives("i-web-2")

    conn =
      conn
      |> assert_has("[data-instance=i-web-2] [data-role=state]", text: "Running")
      |> click_link("Manage web-2")
      |> assert_has("#manage h2", text: "web-2")

    assert js(conn, ids) == before

    # Opening the page again puts it in its new place.
    conn = conn |> visit("/") |> assert_has("[data-phx-main].phx-connected")
    assert js(conn, ids) == ~w(db-1 web-1 web-2 web-10 build-1)
    screenshot(conn, "s70_new_order.png")
  end

  test "S70 the list's settings: someone else saves, and a lost connection", %{conn: conn} do
    conn = open(conn)

    :ok =
      Configuration.change_list(%ListLayout{groups: [{"team", :asc}]}, user("kim@example.com"))

    conn = assert_has(conn, "#group-0", value: "team")
    assert_has(conn, "#list-message", text: "No changes to save.")

    conn = conn |> check("Search in owner") |> assert_has("#list-message", text: "Not saved yet.")
    evaluate(conn, "window.liveSocket.disconnect()")
    :ok = Configuration.change_list(%ListLayout{groups: []}, user("kim@example.com"))

    conn =
      conn
      |> evaluate("window.liveSocket.connect()")
      |> assert_has("#list-message", text: "Someone else has saved other changes meanwhile.")
      |> screenshot("s70_meanwhile.png")

    # What this person chose is still there, and saving puts it in place of the other.
    assert chosen(conn) == ["team", "", ""]

    conn
    |> click_button("Save list settings")
    |> assert_has("#list-message", text: "Saved.")

    assert %{groups: [{"team", :asc}], search: ["owner"]} = Settings.list_layout()
  end
end
