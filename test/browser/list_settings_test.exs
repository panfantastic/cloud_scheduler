defmodule CloudSchedulerWeb.Browser.ListSettingsTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Configuration, Settings, Tick}
  alias CloudScheduler.Inventory.ListLayout

  @moduletag :capture_log

  setup do
    put_setting(:list_layout, nil)
    put_setting(:account_admin_emails, ["sam@example.com", "kim@example.com"])
    account(regions: ["eu-west-1", "us-east-1"])
    at("15:00")
    machine("web-1", :running, %{"environment" => "prod", "client" => "acme", "owner" => "Ann"})
    machine("web-10", :running, %{"environment" => "prod", "client" => "acme"})
    machine("web-2", :stopped, %{"environment" => "prod", "client" => "acme", "team" => "red"})

    machine("db-1", :running, %{"environment" => "prod", "client" => "globex"},
      instance_type: "m5.large"
    )

    machine("build-1", :stopped, %{"environment" => "dev"})
    machine("hidden", :stopped, %{"InstanceScheduler" => nil, "aws:stack" => "x"})
    Tick.start()
  end

  defp machine(name, state, tags, more \\ []),
    do: cloud_instance("i-#{name}", [state: state, tags: Map.put(tags, "Name", name)] ++ more)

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
    [...document.querySelectorAll("#list-settings :is(select, input, button), #preview, main button")]
      .filter(el => el.checkVisibility() && !el.closest("#groups"))
      .map(el => el.getBoundingClientRect())
      .map(r => [r.x, r.y + scrollY, r.width, r.height].map(Math.round))
    """)
  end

  defp chosen(conn),
    do: js(conn, "[...document.querySelectorAll('#groups [name^=group]')].map(el => el.value)")

  # Saving goes back to Settings.
  defp save(conn) do
    conn
    |> click_button("Save list settings")
    |> assert_has("h1", text: "Settings", exact: true)
    |> assert_has("#flash-info", text: "Saved. Everyone now sees the list this way.")
  end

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

    assert chosen(conn) == ["client", "environment"]

    conn =
      conn
      |> click_button("Remove group 2")
      |> refute_has("#group-1")
      |> select("Sort by", option: "Running or stopped")
      |> select("Order of the instances", option: "Stopped first")
      |> assert_has("#preview li:first-child", text: "web-2")

    assert chosen(conn) == ["client"]
    assert headings(conn) == ["acme", "globex", "No client"]
    assert names(conn) == ["web-2", "web-1", "web-10", "db-1", "build-1"]
    assert boxes(conn) == before
    assert Settings.list_layout() == %ListLayout{}

    conn = conn |> save() |> screenshot("s70_saved.png")
    assert %{groups: [{"client", :asc}], sort: {:state, :desc}} = Settings.list_layout()

    conn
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
      |> save()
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
      |> click_link("Provider accounts")
      |> assert_has("#leave-modal[open]")
      |> click_button("Leave")
      |> assert_has("h1", text: "Provider accounts")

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
      |> select("Group by", option: "client")
      |> assert_has("#group-1", value: "environment")

    assert chosen(conn) == ["client", "environment"]

    conn =
      conn
      |> evaluate("document.querySelector('#group-0').focus()")
      |> click_button("Undo changes")
      |> assert_has("#list-message", text: "No changes to save.")
      |> evaluate("document.querySelector('#group-0').focus()")

    :ok =
      Configuration.change_list(%ListLayout{groups: [{"team", :asc}]}, user("kim@example.com"))

    conn = assert_has(conn, "#preview h3:first-child", text: "red")
    assert chosen(conn) == ["team"]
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
    assert chosen(conn) == ["team"]

    save(conn)
    assert %{groups: [{"team", :asc}], search: ["owner"]} = Settings.list_layout()
  end

  test "S75 more groups: added and removed, and Save is lit only for a change", %{conn: conn} do
    tags = for n <- 1..9, into: %{}, do: {"tag#{n}", "x"}
    machine("many", :stopped, tags)
    CloudScheduler.Inventory.Poller.poll_all()

    conn =
      conn
      |> open()
      |> assert_has("#save-list[disabled]")
      |> assert_has("#undo-list[disabled]")
      |> screenshot("s75_as_it_is.png")

    before = boxes(conn)

    # An empty row is no change yet, and offers only what isn't used yet.
    conn =
      conn
      |> click_button("Add a group")
      |> assert_has("#group-2:focus")
      |> assert_has("#add-group[disabled]")
      |> assert_has("#save-list[disabled]")
      |> refute_has("#group-2 option[value=client]")
      |> click_button("Remove group 3")
      |> refute_has("#group-2")
      |> assert_has("#groups-heading:focus")
      |> click_button("Add a group")
      |> select("#group-2", "Then by", option: "owner")
      |> assert_has("#save-list:enabled")
      |> assert_has("#undo-list:enabled")
      |> screenshot("s75_three.png")

    # The usual number of rows moves nothing below them.
    assert chosen(conn) == ["environment", "client", "owner"]
    assert boxes(conn) == before

    # The second half of a double click hits no other row.
    conn =
      conn
      |> evaluate("""
      (() => {
        const button = document.querySelector("#groups [aria-label='Remove group 1']")
        const {x, y} = button.getBoundingClientRect()
        button.click()
        setTimeout(() => document.elementFromPoint(x + 5, y + 5).click(), 200)
      })()
      """)
      |> refute_has("#group-2")

    Process.sleep(500)
    assert chosen(conn) == ["client", "owner"]

    conn =
      Enum.reduce(1..8, conn, fn n, conn ->
        conn
        |> click_button("Add a group")
        |> select("#group-#{n + 1}", "Then by", option: "tag#{n}")
        |> assert_has("#group-#{n + 1}", value: "tag#{n}")
      end)
      |> assert_has("#add-group[disabled]")
      |> assert_has("#groups", text: "Ten groups is the most.")
      |> screenshot("s75_ten.png")
      |> save()

    assert length(Settings.list_layout().groups) == 10

    # None at all is one list.
    conn = conn |> within("#list-summary", &click_link(&1, "Edit")) |> assert_has("#group-9")

    Enum.reduce(10..1//-1, conn, fn n, conn ->
      conn |> click_button("Remove group #{n}") |> refute_has("#group-#{n - 1}")
    end)
    |> assert_has("#groups", text: "Not grouped")
    |> screenshot("s75_none.png")
    |> save()

    assert Settings.list_layout().groups == []
  end

  test "S72 AWS details: apart from the tags, to group, search and filter by", %{conn: conn} do
    machine("us-1", :stopped, %{"region" => "north"},
      region: "us-east-1",
      instance_type: "t3.micro"
    )

    CloudScheduler.Inventory.Poller.poll_all()

    conn =
      conn
      |> open()
      |> assert_has("#aws-details tbody tr", count: 3)
      |> refute_has("#tags td", text: "Instance type")
      |> select("Group by", option: "Region")
      |> click_button("Remove group 2")
      |> assert_has("#preview h3", text: "eu-west-1")
      |> assert_has("#preview h3", text: "us-east-1")
      |> check("Search in region", exact: true)
      |> check("Filter by region (tag)")
      |> check("Search in instance type")
      |> check("Filter by region", exact: true)
      |> check("Filter by instance type")
      |> check("Filter by running or stopped")
      |> assert_has("#preview label", text: "Running or stopped")
      |> assert_has("#preview [data-preview=db-1]", text: "m5.large")
      |> screenshot("s72_settings.png")
      |> save()
      |> assert_has("#list-summary", text: "Grouped by region.")
      |> visit("/")
      |> assert_has("[data-phx-main].phx-connected")
      |> assert_has("[data-group=us-east-1] [data-instance]", count: 1)
      |> assert_has("[data-instance=i-db-1] [data-part=name]", text: "m5.large")
      |> click_link("Manage db-1")
      |> assert_has("#manage [data-role=type]", text: "m5.large")
      |> screenshot("s72_list.png")
      |> type("#filters [type=search]", "us-ea")
      |> assert_has("[data-instance]", count: 1)
      |> assert_has("[data-instance=i-us-1]")
      |> evaluate("document.querySelector('#filters [type=search]').select()")
      |> type("#filters [type=search]", "m5.l")
      |> assert_has("[data-instance]", count: 1)
      |> assert_has("[data-instance=i-db-1]")
      |> visit("/")
      |> assert_has("[data-phx-main].phx-connected")
      |> select("Region", option: "us-east-1", exact: true)
      |> assert_has("[data-instance]", count: 1)
      |> select("Region", option: "All", exact: true)
      |> select("Region (tag)", option: "north")
      |> assert_has("[data-instance]", count: 1)
      |> select("Region (tag)", option: "All")
      |> select("Instance type", option: "t3.micro")
      |> assert_has("[data-instance]", count: 1)

    screenshot(conn, "s72_filtered.png")
  end

  test "S72 AWS details: a row that no longer matches running or stopped stays", ctx do
    :ok = Configuration.change_list(%ListLayout{filters: ["aws:detail:state"]}, user())

    conn =
      ctx.conn
      |> visit("/")
      |> assert_has("[data-phx-main].phx-connected")
      |> select("Running or stopped", option: "Stopped")
      |> assert_has("[data-instance]", count: 2)

    CloudScheduler.FakeProvider.change_instance("i-web-2", state: :running)
    CloudScheduler.FakeProvider.change_instance("i-web-1", state: :stopped)
    event_arrives("i-web-2")
    event_arrives("i-web-1")

    conn =
      conn
      |> assert_has("[data-instance=i-web-2] [data-role=state]", text: "Running")
      |> click_link("Manage build-1")
      |> assert_has("#manage h2", text: "build-1")
      |> assert_has("[data-instance]", count: 2)
      |> refute_has("[data-instance=i-web-1]")

    # Choosing again looks at them afresh.
    conn
    |> select("Running or stopped", option: "Running")
    |> assert_has("[data-instance=i-web-2]")
    |> assert_has("[data-instance]", count: 3)
    |> select("Running or stopped", option: "Stopped")
    |> assert_has("[data-instance=i-web-1]")
    |> assert_has("[data-instance]", count: 2)
  end

  test "S72 AWS details: rows stay in the preview too, and a mangled link hides nothing", ctx do
    :ok = Configuration.change_list(%ListLayout{filters: ["aws:detail:state"]}, user())

    conn =
      ctx.conn
      |> open()
      |> select("Running or stopped", option: "Stopped")
      |> assert_has("[data-preview]", count: 2)

    CloudScheduler.FakeProvider.change_instance("i-web-2", state: :running)
    event_arrives("i-web-2")

    conn
    |> assert_has("[data-preview=web-2]", text: "Running")
    |> assert_has("[data-preview]", count: 2)
    |> visit("/?tags[aws:detail:state]=nonsense")
    |> assert_has("[data-instance]", count: 5)
    |> visit("/?tags[aws:detail:state]=Stopped")
    |> assert_has("[data-instance]", count: 1)
  end
end
