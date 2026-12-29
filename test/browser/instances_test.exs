defmodule CloudSchedulerWeb.Browser.InstancesTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{FakeEventSource, FakeProvider, Inventory, Tick}
  alias CloudScheduler.Inventory.Events

  @moduletag :capture_log

  defp open(conn, path \\ "/") do
    conn |> visit(path) |> assert_has("[data-phx-main].phx-connected")
  end

  defp group(labels), do: ~s([data-group="#{Enum.join(labels, ", ")}"])
  defp row(id), do: ~s([data-instance="#{id}"])

  test "S4 not managed: hidden until asked for, then shown without actions", %{conn: conn} do
    account()
    cloud_instance("i-on", state: :running)
    cloud_instance("i-none", state: :running, tags: %{"InstanceScheduler" => nil})
    cloud_instance("i-false", state: :running, tags: %{"InstanceScheduler" => "false"})
    Tick.start()

    conn
    |> open()
    |> assert_has(row("i-on"))
    |> refute_has(row("i-none"))
    |> refute_has(row("i-false"))
    |> check("Show unmanaged")
    |> assert_has(row("i-none"), text: "Not managed: no tag")
    |> assert_has(row("i-false"), text: "Not managed: InstanceScheduler is false")
    |> assert_has("#{row("i-on")} a", text: "Manage")
    |> refute_has("#{row("i-none")} a", text: "Manage")
    |> refute_has("#{row("i-false")} a", text: "Manage")
    |> screenshot("s4_not_managed.png")
    |> uncheck("Show unmanaged")
    |> refute_has(row("i-none"))
  end

  test "S25 grouping: search by name or ID, and a filter for each tag", %{conn: conn} do
    account()

    cloud_instance("i-aaa",
      tags: %{"Name" => "web-1", "environment" => "prod", "client" => "acme"}
    )

    cloud_instance("i-bbb",
      tags: %{"Name" => "web-2", "environment" => "dev", "client" => "acme"}
    )

    cloud_instance("i-ccc",
      tags: %{"Name" => "db-1", "environment" => "dev", "client" => "globex"}
    )

    Tick.start()

    conn
    |> visit("/")
    |> assert_has("[data-phx-main].phx-connected")
    |> assert_has("[data-instance]", count: 3)
    |> type("#filters [type=search]", "WEB")
    |> assert_has("[data-instance]", count: 2)
    |> refute_has("[data-instance=i-ccc]")
    |> select("Environment", option: "dev")
    |> assert_has("[data-instance]", count: 1)
    |> assert_has("[data-instance=i-bbb]")
    |> screenshot("s25_search.png")
    |> evaluate("document.querySelector('#filters [type=search]').select()")
    |> type("#filters [type=search]", "i-c")
    |> assert_has("[data-instance=i-ccc]")
    |> assert_has("[data-instance]", count: 1)
    |> select("Client", option: "acme")
    |> refute_has("[data-instance]")
  end

  test "S25 grouping: by environment then client, then by client alone", %{conn: conn} do
    account = account()
    cloud_instance("i-acme", tags: %{"environment" => "prod", "client" => "acme"})
    cloud_instance("i-globex", tags: %{"environment" => "prod", "client" => "globex"})
    cloud_instance("i-bastion", tags: %{"environment" => "prod"})
    cloud_instance("i-upper", tags: %{"environment" => "Prod", "client" => "acme"})
    cloud_instance("i-dev", tags: %{"environment" => "dev"})
    cloud_instance("i-bare")
    Tick.start()

    conn =
      conn
      |> open()
      |> assert_has("#{group(["prod", "acme"])} #{row("i-acme")}")
      |> assert_has("#{group(["prod", "acme"])} #{row("i-upper")}")
      |> assert_has("#{group(["prod", "globex"])} #{row("i-globex")}")
      |> assert_has("#{group(["prod", "No client"])} #{row("i-bastion")}")
      |> assert_has("#{group(["dev"])} > ul > #{row("i-dev")}")
      |> assert_has("#instances > section:last-child > h2", text: "No environment")
      |> assert_has("#instances > section", count: 5)
      |> screenshot("s25_grouped_by_environment.png")
      |> select("Client", option: "acme")
      |> refute_has(row("i-globex"))
      |> assert_has(row("i-upper"))
      |> select("Client", option: "All")

    conn
    |> visit("/accounts/#{account.id}/edit")
    |> assert_has("[data-phx-main].phx-connected")
    |> fill_in("Group by these tags, in order, with commas between", with: "client, Cost Centre")
    |> click_button("Save")
    |> assert_has("dd", text: "client, Cost Centre")
    |> click_link("Instances")
    |> assert_has("#{group(["acme"])} > ul > #{row("i-upper")}")
    |> assert_has("#instances > section:last-child > h2", text: "No client")
    |> assert_has("#{group(["No client"])} #{row("i-dev")}")
    |> refute_has(group(["prod"]))
    |> screenshot("s25_grouped_by_client.png")
  end

  test "S27 events arrive: the page updates without a poll", %{conn: conn} do
    account()
    account(name: "Lab", account_ref: "222222222222")
    cloud_instance("i-1")
    cloud_instance("i-lab", account_ref: "222222222222")
    Tick.start()

    conn =
      conn |> open() |> assert_has("#{group(["Lab"])} #{row("i-lab")}", text: "Stopped")

    polls = length(FakeProvider.calls(:list_instances))
    FakeProvider.change_instance("i-lab", state: :running)
    event = FakeEventSource.event("222222222222", "eu-west-1", "i-lab")
    FakeEventSource.send_events("queue", [event])
    {:ok, 1} = Events.handle_batch(queue())

    conn
    |> assert_has(row("i-lab"), text: "Running")
    |> assert_has(row("i-1"), text: "Stopped")
    |> screenshot("s27_event_arrived.png")

    assert length(FakeProvider.calls(:list_instances)) == polls
  end

  test "S31 can't be controlled: greyed out with no controls", %{conn: conn} do
    account()
    cloud_instance("i-spot", state: :running, spot?: true)
    cloud_instance("i-plain", state: :running)
    Tick.start()

    conn
    |> open()
    |> assert_has("#{row("i-spot")}[aria-disabled=true].opacity-40")
    |> assert_has("#{row("i-plain")} a", text: "Manage")
    |> refute_has("#{row("i-spot")} a", text: "Manage")
    |> refute_has("#{row("i-plain")}[aria-disabled]")
    |> screenshot("s31_cant_be_controlled.png")
  end

  test "S12 failed poll: the error shows in the app", %{conn: conn} do
    account()
    cloud_instance("i-1", state: :running)
    Tick.start()
    conn = open(conn)

    FakeProvider.fail([], "RequestLimitExceeded: slow down")
    Inventory.Poller.poll_all()

    conn
    |> assert_has("#problems",
      text: "Can't reach AWS, state is out of date, contact support. Affected: Main eu-west-1"
    )
    |> assert_has(row("i-1"), text: "Running")
    |> screenshot("s12_failed_poll.png")
    |> click_link("See what went wrong")
    |> assert_has("[data-region=eu-west-1]", text: "RequestLimitExceeded: slow down")
  end

  test "S49 can't be read: the instances are marked, for everyone", %{conn: conn} do
    put_setting(:account_admin_emails, [])
    account(regions: ["eu-west-1", "eu-west-2", "eu-west-3", "eu-north-1", "eu-south-1"])
    cloud_instance("i-1", state: :running)
    cloud_instance("i-2", region: "eu-west-2")
    at("15:00")
    Tick.start()
    mark = "[data-role=unreachable]"

    conn =
      conn |> open() |> click_link("Manage i-1") |> assert_has("#choices") |> refute_has(mark)

    conn = place(conn, :before)

    for region <- ["eu-west-1", "eu-west-3", "eu-north-1", "eu-south-1"] do
      FakeProvider.fail([region: region], "Can't assume arn:aws:iam::111111111111:role/x")
    end

    at("15:07")
    Inventory.Poller.poll_all()

    conn =
      conn
      |> assert_has("#{row("i-1")} #{mark}")
      |> assert_has("#{row("i-1")}", text: "Running")
      |> refute_has("#{row("i-2")} #{mark}")
      |> assert_has("#manage #{mark}")
      |> assert_has("#notice",
        text:
          "Can't reach AWS, state is out of date, contact support. Last known state: today at 15:00."
      )
      |> refute_has("body", text: "role/x")
      |> screenshot("s49_cannot_be_read.png")
      |> place(:after)

    assert_receive {:before, places}
    assert_receive {:after, ^places}

    FakeProvider.recover()
    Inventory.Poller.poll_all()
    conn |> refute_has(mark) |> assert_has("#{row("i-1")}", text: "Running")
  end

  defp place(conn, name) do
    test = self()

    evaluate(
      conn,
      """
      [...document.querySelectorAll("[data-instance] a, #manage button, #manage input")]
        .map(el => el.getBoundingClientRect()).map(r => [r.x, r.y].map(Math.round))
      """,
      &send(test, {name, &1})
    )
  end
end
