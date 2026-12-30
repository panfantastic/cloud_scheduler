defmodule CloudSchedulerWeb.Browser.HistoryTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Clock, Configuration, Operations, Scheduling, Tick}

  setup do
    put_setting(:account_admin_emails, ["sam@example.com"])
    at("15:00")
    account()
    cloud_instance("i-1", tags: %{"Name" => "web-1"})
    Tick.start()
    {:ok, instance: seen("i-1")}
  end

  # Runs that are over, the oldest first.
  defp past_runs(instance, count) do
    for n <- count..1//-1 do
      at = DateTime.shift(Clock.now(), hour: -n)

      Scheduling.create_run!(%{
        instance_id: instance.id,
        origin: :external,
        status: :running,
        started_at: at,
        stop_mode: :indefinite
      })
      |> Scheduling.update_run!(%{status: :ended, end_reason: :external_stop, ended_at: at})
    end
  end

  defp moved(run, count) do
    for n <- count..1//-1 do
      at = DateTime.shift(Clock.now(), minute: -n)

      Operations.create_action!(%{
        run_id: run.id,
        action: :adjust,
        source: :user,
        requested_by_id: user().id,
        new_stop_at: DateTime.shift(at, hour: 3),
        new_stop_mode: :at,
        status: :done,
        requested_at: at,
        timed_from: at
      })
    end
  end

  defp open(conn, path),
    do: conn |> visit(path) |> assert_has("[data-phx-main].phx-connected")

  test "S88 the history: older runs come when asked for, and stay", ctx do
    past_runs(ctx.instance, 120)

    conn =
      ctx.conn
      |> open("/instances/#{ctx.instance.id}")
      |> assert_has("#history-kept", text: "deleted 30 days after it ends")
      |> assert_has("[data-run]", count: 50)
      |> click_button("Show older runs")
      |> assert_has("[data-run]", count: 100)

    # A new one comes on top, and none of the others goes.
    past_runs(ctx.instance, 1)
    CloudScheduler.Inventory.broadcast_change()

    conn
    |> assert_has("[data-run]", count: 101)
    |> screenshot("s88_history.png", full_page: true)
    |> click_button("Show older runs")
    |> assert_has("[data-run]", count: 121)
    |> refute_has("#show-older")
  end

  test "S88 the history: a run with very many changes is short until asked", ctx do
    [long, short] = past_runs(ctx.instance, 2)
    moved(long, 25)
    moved(short, 10)

    ctx.conn
    |> open("/instances/#{ctx.instance.id}")
    |> assert_has("[data-run='#{short.id}'] li", count: 10)
    |> refute_has("[data-run='#{short.id}'] button")
    |> assert_has("[data-run='#{long.id}'] li", count: 10)
    |> screenshot("s88_long_run.png", full_page: true)
    |> click_button("Show 15 earlier changes")
    |> assert_has("[data-run='#{long.id}'] li", count: 25)
    |> click_button("Show only the latest 10 changes")
    |> assert_has("[data-run='#{long.id}'] li", count: 10)
  end

  test "S88 the history: older changes of the settings", ctx do
    for name <- Configuration.names(),
        do: put_setting(name, Application.fetch_env!(:cloud_scheduler, name))

    for n <- 1..60, do: :ok = Configuration.change(%{default_run_minutes: "#{n}"}, user())

    ctx.conn
    |> open("/settings")
    |> assert_has("#changes > li", count: 50)
    |> click_button("Show older changes")
    |> assert_has("#changes > li", count: 60)
    |> assert_has("#changes", text: "180 to 1 minutes")
    |> refute_has("#show-older")
    |> screenshot("s88_settings.png", full_page: true)
  end

  test "S88 the history: keeping it for fewer days asks first", ctx do
    for name <- Configuration.names(),
        do: put_setting(name, Application.fetch_env!(:cloud_scheduler, name))

    conn =
      ctx.conn
      |> open("/settings")
      |> fill_in("Keep history for", with: "7")
      |> click_button("Save settings")
      |> assert_has("#days-modal[open]", text: "Delete older history?")
      |> assert_has("#days-modal[open]", text: "History is kept for 7 days instead of 30")
      |> refute_has("#days-modal", text: "Events are kept")
      |> screenshot("s88_fewer_days.png")

    assert CloudScheduler.Settings.run_history_days() == 30

    conn
    |> click_button("Save and delete")
    |> assert_has("#saved", text: "Saved. This counts from now.")
    |> assert_has("#changes", text: "Keep history for: 30 to 7 days")

    assert CloudScheduler.Settings.run_history_days() == 7
  end
end
