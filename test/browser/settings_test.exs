defmodule CloudSchedulerWeb.Browser.SettingsTest do
  use CloudSchedulerWeb.BrowserCase

  alias CloudScheduler.{Configuration, Settings}

  setup do
    for name <- Configuration.names(),
        do: put_setting(name, Application.fetch_env!(:cloud_scheduler, name))

    put_setting(:account_admin_emails, ["sam@example.com", "kim@example.com"])
    at("15:00")
  end

  defp open(conn) do
    conn
    |> visit("/")
    |> click_link("Settings")
    |> assert_has("h1", text: "Settings")
    |> assert_has("[data-phx-main].phx-connected")
  end

  test "S51 settings: keeping events for fewer days asks first", %{conn: conn} do
    conn =
      conn
      |> open()
      |> fill_in("Keep events for", with: "7")
      |> click_button("Save settings")
      |> assert_has("#days-modal[open]", text: "kept for 7 days instead of 30")
      |> screenshot("s51_fewer_days.png")

    assert Settings.event_log_days() == 30

    conn =
      conn
      |> click_button("Save and delete")
      |> assert_has("#saved", text: "Saved. This counts from now.")
      |> assert_has("#changes", text: "Keep events for: 30 to 7 days")

    assert Settings.event_log_days() == 7

    # More days delete nothing.
    conn
    |> fill_in("Keep events for", with: "60")
    |> click_button("Save settings")
    |> assert_has("#changes", text: "Keep events for: 7 to 60 days")
  end

  test "S51 settings: changed, with who did it", %{conn: conn} do
    conn = conn |> open() |> assert_has("#warn_minutes", value: "15")
    assert_has(conn, "#save-settings[disabled]")
    before = places(conn)

    conn =
      conn
      |> fill_in("Warn this long before a stop", with: "10")
      |> assert_has("#error-quiet_poll_minutes", text: "at most 5")
      |> assert_has("#save-settings[disabled]")
      |> assert_has("#saved", text: "Put right what is marked, and then save.")
      |> screenshot("s51_mistake.png")

    assert places(conn) == before
    assert Settings.warn_minutes() == 15

    conn =
      conn
      |> fill_in("Ask AWS after hearing nothing for", with: "5")
      |> refute_has("#error-quiet_poll_minutes", text: "at most")
      |> press("#quiet_poll_minutes", "Enter")

    Process.sleep(300)
    assert Settings.warn_minutes() == 15

    conn =
      conn
      |> assert_has("#help-default_timezone", text: "the local time of its instance's AWS region")
      |> choose_zone("#default_timezone", "Asia/Tokyo")
      |> click_button("Save settings")
      |> assert_has("#saved", text: "Saved. This counts from now.")
      |> assert_has("#changes", text: "15 to 10 minutes")
      |> assert_has("#changes", text: "7 to 5 minutes")
      |> assert_has("#changes", text: "Europe/London to Asia/Tokyo")
      |> assert_has("#changes li", count: 3)
      |> assert_has("#changes", text: "sam@example.com")
      |> assert_has("#version", text: "Version 0.")
      |> screenshot("s51_saved.png")

    assert Settings.warn_minutes() == 10
    assert Settings.quiet_poll_minutes() == 5
    assert Settings.default_timezone() == "Asia/Tokyo"

    assert_has(conn, "#save-settings[disabled]")
  end

  test "S76 lit for a change: the settings' Save", %{conn: conn} do
    conn
    |> open()
    |> assert_has("#save-settings[disabled]")
    |> assert_has("#saved", text: "No changes to save.")
    |> fill_in("Warn this long before a stop", with: "16")
    |> assert_has("#save-settings:enabled")
    |> refute_has("#saved", text: "No changes")
    |> fill_in("Warn this long before a stop", with: "15")
    |> assert_has("#save-settings[disabled]")
    |> assert_has("#saved", text: "No changes to save.")
  end

  test "S51 settings: two people change different ones, and both stay", %{conn: conn} do
    conn = conn |> open() |> fill_in("How long a start lasts", with: "60")
    :ok = Configuration.change(%{warn_minutes: "30"}, user("kim@example.com"))

    conn
    |> assert_has("#changes", text: "kim@example.com")
    |> assert_has("#warn_minutes", value: "30")
    |> assert_has("#default_run_minutes", value: "60")
    |> click_button("Save settings")
    |> assert_has("#saved", text: "Saved.")
    |> screenshot("s51_two_people.png")

    assert {Settings.warn_minutes(), Settings.default_run_minutes()} == {30, 60}
  end

  test "S51 settings: a lost connection doesn't undo what someone else saved", %{conn: conn} do
    conn =
      conn
      |> open()
      |> fill_in("How long a start lasts", with: "60")
      |> assert_has("#default_run_minutes", value: "60")
      # The cursor is in a field that Kim changes meanwhile.
      |> evaluate(~s|document.querySelector("#warn_minutes").focus()|)

    evaluate(conn, "window.liveSocket.disconnect()")
    :ok = Configuration.change(%{warn_minutes: "30"}, user("kim@example.com"))

    conn
    |> evaluate("window.liveSocket.connect()")
    |> assert_has("#changes", text: "kim@example.com")
    |> assert_has("#default_run_minutes", value: "60")
    |> fill_in("Give up on a start or stop after", with: "20")
    |> click_button("Save settings")
    |> assert_has("#saved", text: "Saved.")

    assert {Settings.warn_minutes(), Settings.default_run_minutes()} == {30, 60}
    assert Settings.action_give_up_minutes() == 20
  end

  test "S92 the channels: the default one is set, and has a Save of its own", %{conn: conn} do
    conn =
      conn
      |> open()
      |> assert_has("#save-slack[disabled]")
      |> assert_has("#slack-saved", text: "No changes to save.")
      |> fill_in("How long a start lasts", with: "60")

    before = places(conn)

    conn =
      conn
      |> fill_in("Default channel", with: "ops, prod")
      |> assert_has("#default_slack_channel-error", text: "Type the name or ID of one channel")
      |> assert_has("#save-slack[disabled]")
      |> screenshot("s92_settings_mistake.png")

    assert places(conn) == before

    conn =
      conn
      |> fill_in("Default channel", with: "#instance-alerts")
      |> assert_has("#save-slack:enabled")
      |> assert_has("#slack-saved", text: "Not saved yet.")
      |> press("#default_slack_channel", "Enter")
      |> assert_has("#save-settings:enabled")
      |> click_button("#save-slack", "Save")
      |> assert_has("#slack-saved", text: "Saved. This counts from now.")
      |> assert_has("#default_slack_channel", value: "instance-alerts")
      |> screenshot("s92_settings.png")

    assert places(conn) == before

    # The other form still has what was typed there.
    assert Settings.default_slack_channel() == "instance-alerts"
    assert Settings.default_run_minutes() == 180

    conn
    |> assert_has("#default_run_minutes", value: "60")
    |> assert_has("#changes", text: "Default Slack channel: none to instance-alerts")
    |> click_button("Save settings")
    |> assert_has("#saved", text: "Saved.")
    |> fill_in("Default channel", with: "")
    |> click_button("#save-slack", "Save")
    |> assert_has("#changes", text: "Default Slack channel: instance-alerts to none")

    assert Settings.default_slack_channel() == nil
    assert Settings.default_run_minutes() == 60
  end

  test "S96 a silent instance: the tag is set beside the default channel", %{conn: conn} do
    conn = open(conn)
    before = places(conn)

    conn =
      conn
      |> fill_in("Tag that silences an instance", with: String.duplicate("x", 129))
      |> assert_has("#silence_tag_key-error", text: "Type the key of one tag")
      |> assert_has("#save-slack[disabled]")

    assert places(conn) == before

    conn =
      conn
      |> fill_in("Tag that silences an instance", with: "scheduler_silent")
      |> fill_in("Default channel", with: "ops")
      |> click_button("#save-slack", "Save")
      |> assert_has("#slack-saved", text: "Saved. This counts from now.")
      |> assert_has("#changes", text: "Tag that silences an instance: none to scheduler_silent")
      |> screenshot("s96_settings.png")

    assert places(conn) == before

    assert {Settings.default_slack_channel(), Settings.silence_tag_key()} ==
             {"ops", "scheduler_silent"}
  end

  test "S97 the tag for a channel: it is set beside the default channel", %{conn: conn} do
    conn = open(conn)
    before = places(conn)

    conn =
      conn
      |> fill_in("Tag that names a Slack channel", with: String.duplicate("x", 129))
      |> assert_has("#channel_tag_key-error", text: "Type the key of one tag")
      |> assert_has("#save-slack[disabled]")

    assert places(conn) == before

    conn =
      conn
      |> fill_in("Tag that names a Slack channel", with: "slack_channel")
      |> click_button("#save-slack", "Save")
      |> assert_has("#slack-saved", text: "Saved. This counts from now.")
      |> assert_has("#changes", text: "Tag that names a Slack channel: none to slack_channel")
      |> refute_has("[data-role=mixed-tags]")
      |> screenshot("s97_settings.png", full_page: true)

    assert places(conn) == before
    assert Settings.channel_tag_key() == "slack_channel"
  end

  test "S97 the tag for a channel: accounts had different ones, and one is chosen",
       %{conn: conn} do
    tags_differed()

    conn =
      conn
      |> open()
      |> assert_has("[data-role=mixed-tags]", text: "slack (Main), channel (Second)")
      |> assert_has("#changes", text: "slack (Main), channel (Second) to none")
      |> assert_has("#changes", text: "From the accounts, by an update of the app")
      |> screenshot("s97_settings_differ.png", full_page: true)

    before = places(conn)

    conn =
      conn
      |> fill_in("Tag that names a Slack channel", with: "slack")
      |> click_button("#save-slack", "Save")
      |> assert_has("#slack-saved", text: "Saved.")
      |> refute_has("[data-role=mixed-tags]")

    assert places(conn) == before

    conn
    |> visit("/settings")
    |> assert_has("#slack")
    |> evaluate("document.querySelectorAll('[data-role=mixed-tags]').length", &assert(&1 == 0))
  end

  test "S97 the tag for a channel: accounts had different ones, and none is chosen",
       %{conn: conn} do
    tags_differed()
    conn = open(conn)
    before = places(conn)

    conn =
      conn
      |> click_button("Use no tag")
      |> refute_has("[data-role=mixed-tags]")
      |> assert_has("#changes", text: "Tag that names a Slack channel: none")

    assert places(conn) == before
    assert Settings.channel_tag_key() == nil
    assert Configuration.mixed_channel_tags() == nil
    assert hd(Configuration.history()).changed_by.email == "sam@example.com"

    conn
    |> visit("/settings")
    |> assert_has("#slack")
    |> evaluate("document.querySelectorAll('[data-role=mixed-tags]').length", &assert(&1 == 0))
  end

  test "S92 the channels: a lost connection keeps what is typed in both forms", %{conn: conn} do
    conn =
      conn
      |> open()
      |> fill_in("How long a start lasts", with: "60")
      |> fill_in("Default channel", with: "ops")
      |> assert_has("#save-slack:enabled")

    evaluate(conn, "window.liveSocket.disconnect()")
    :ok = Configuration.change(%{warn_minutes: "30"}, user("kim@example.com"))

    conn
    |> evaluate("window.liveSocket.connect()")
    |> assert_has("#changes", text: "kim@example.com")
    |> assert_has("#default_run_minutes", value: "60")
    |> assert_has("#default_slack_channel", value: "ops")
    |> click_button("#save-slack", "Save")
    |> assert_has("#slack-saved", text: "Saved.")
    |> click_button("Save settings")
    |> assert_has("#saved", text: "Saved.")

    assert {Settings.warn_minutes(), Settings.default_run_minutes()} == {30, 60}
    assert Settings.default_slack_channel() == "ops"
  end

  @tag browser_context_opts: [
         viewport: %{width: 400, height: 800},
         extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
       ]
  test "S51 settings: nothing moves on a narrow screen", %{conn: conn} do
    conn = conn |> visit("/settings") |> assert_has("[data-phx-main].phx-connected")
    before = places(conn)

    conn =
      conn
      |> fill_in("Warn this long before a stop", with: "ten")
      |> assert_has("#save-settings[disabled]")
      |> assert_has("#saved", text: "Put right what is marked")
      |> assert_has("#error-warn_minutes", text: "Type a whole number from 2 to 1440.")
      |> screenshot("s51_narrow.png")

    assert places(conn) == before

    conn =
      conn
      |> fill_in("Default channel", with: "ops, prod")
      |> assert_has("#default_slack_channel-error", text: "Type the name or ID of one channel")
      |> assert_has("#slack-saved", text: "Put right what is marked")
      |> screenshot("s92_settings_narrow.png")

    assert places(conn) == before
  end

  defp places(conn) do
    test = self()

    evaluate(
      conn,
      """
      [...document.querySelectorAll("main button:not([hidden]), main input:not([type=hidden]), main select, main label, main h2")]
        .filter(el => !el.closest("dialog"))
        .map(el => el.getBoundingClientRect())
        .map(r => [r.x, r.y + window.scrollY, r.width, r.height].map(Math.round))
      """,
      &send(test, {:places, &1})
    )

    assert_receive {:places, places}
    assert length(places) >= 15
    places
  end
end
