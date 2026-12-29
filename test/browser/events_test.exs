defmodule CloudSchedulerWeb.Browser.EventsTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{FakeEventSource, FakeProvider, Tick}
  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.{AccountSwitch, EventListener, EventQueues}

  @moduletag :capture_log
  @moduletag browser_context_opts: [
               timezone_id: "Europe/London",
               extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
             ]

  @ref "111111111111"

  defp arrive(events) do
    [queue] = EventQueues.all()
    FakeEventSource.send_events(queue.arn, events)
    EventListener.turn(queue)
  end

  defp event(opts \\ []), do: FakeEventSource.event(@ref, "eu-west-1", "i-1", opts)

  test "S62 the event log: new events wait until someone asks for them", %{conn: conn} do
    account(event_queue_name: "scheduler")
    cloud_instance("i-1", tags: %{"Name" => "web-1"}, state: :running)
    at("15:00")
    Tick.start()

    conn =
      conn
      |> visit("/accounts")
      |> assert_has("[data-phx-main].phx-connected")
      |> click_link("Events of Main")
      |> assert_has("h1", text: "Events of Main")
      |> assert_has("#no-events", text: "No events in the last 30 days.")
      |> assert_has("#show-new[disabled]", text: "No new events")

    arrive([event(detail: "running", at: utc("14:59"))])

    conn =
      conn
      |> click_button("Show 1 new event")
      |> assert_has("[data-event]", count: 1)
      |> assert_has("[data-event]", text: "Today at 15:00:00")
      |> assert_has("[data-event]", text: "Today at 14:59:00")
      |> assert_has("[data-event]", text: "web-1")
      |> assert_has("[data-event]", text: "It is running")
      |> assert_has("[data-event]", text: "AWS said that it was running.")

    at("15:05")
    FakeProvider.fail([call: :get_instance], "RequestLimitExceeded")
    arrive([event(kind: :tag_change, detail: "InstanceScheduler")])
    at("15:06")
    arrive([])

    conn =
      conn
      |> assert_has("#show-new", text: "Show 1 new event")
      # Nothing moved meanwhile.
      |> assert_has("[data-event]", count: 1)
      |> click_button("Show 1 new event")
      |> assert_has("[data-event]", count: 2)
      |> assert_has("#show-new[disabled]", text: "No new events")
      |> assert_has("[data-event]", text: "Changed tags: InstanceScheduler")
      |> assert_has("[data-role=again]", text: "Came 2 times, last today at 15:06:00")
      |> assert_has("[data-role=note].text-error", text: "RequestLimitExceeded")
      |> screenshot("s62_events.png")

    # One that comes again is no new event, but its line is out of date.
    FakeProvider.recover()
    at("15:07")
    arrive([])

    conn =
      conn
      |> assert_has("#show-new", text: "Update the list")
      |> assert_has("[data-role=note].text-error")
      |> click_button("Update the list")
      |> assert_has("[data-role=again]", text: "Came 3 times")
      |> refute_has("[data-role=note].text-error")
      |> assert_has("#show-new[disabled]", text: "No new events")

    arrive([FakeEventSource.event(@ref, "eu-west-9", "i-1", [])])
    arrive(for _n <- 1..59, do: event())

    conn
    |> click_button("Show 60 new events")
    |> assert_has("[data-event]", count: 50)
    |> click_button("Show older events")
    |> assert_has("[data-event]", count: 62)
    |> refute_has("#show-older")
  end

  test "S67 what a poll finds: each line says how the app found out", %{conn: conn} do
    account(event_queue_name: "scheduler")
    cloud_instance("i-1", tags: %{"Name" => "web-1"}, state: :running)
    at("15:00")
    Tick.start()
    arrive([event(detail: "running", at: utc("14:59"))])

    conn =
      conn
      |> visit("/accounts/#{seen("i-1").account_id}/events")
      |> assert_has("[data-phx-main].phx-connected")

    at("15:07")
    FakeProvider.change_instance("i-1", state: :stopped)
    cloud_instance("i-2", tags: %{"Name" => "batch-1"}, state: :running)
    Inventory.Poller.poll_all()

    conn
    |> assert_has("[data-event]", count: 1)
    |> click_button("Show 2 new events")
    |> assert_has("[data-event]", count: 3)
    |> assert_has("[data-event]", text: "From an event")
    |> assert_has("[data-event]", text: "Found by polling", count: 2)
    |> assert_has("[data-event]", text: "After today at 15:00:00", count: 2)
    |> assert_has("[data-event]", text: "It was stopped outside the app")
    |> assert_has("[data-event]", text: "New instance, running")
    |> assert_has("[data-event]", text: "batch-1")
    |> screenshot("s67_polling.png")
  end

  test "S62 the event log: an account without a queue says so", %{conn: conn} do
    account = account()

    conn
    |> visit("/accounts/#{account.id}/events")
    |> assert_has("#queue", text: "has no event queue, so it is kept up to date by polling")
    |> screenshot("s62_no_queue.png")
  end

  test "S62 the event log: says why an event was ignored, and why none come", %{conn: conn} do
    account = account(event_queue_name: "scheduler")
    at("15:00")
    Tick.start()
    arrive([FakeEventSource.event(@ref, "eu-west-9", "i-1", [])])
    [queue] = EventQueues.all()
    FakeEventSource.fail("AccessDenied", queue.arn)
    EventListener.turn(queue)

    conn =
      conn
      |> visit("/accounts/#{account.id}/events")
      |> assert_has("[data-role=note]", text: "Ignored. eu-west-9 isn't one of the account's")
      |> assert_has("#queue", text: "Can't read the event queue in eu-west-1: AccessDenied.")

    AccountSwitch.off(account)
    Inventory.broadcast_change()
    assert_has(conn, "#queue", text: "The account is switched off")
  end
end
