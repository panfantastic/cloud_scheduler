defmodule CloudScheduler.SettingsTest do
  use ExUnit.Case

  import ExUnit.CaptureLog

  alias CloudScheduler.Settings

  @valid [auth_email_header: "x-forwarded-email", dev_user_email: nil]

  test "warns when an address is in both the proxy and the admin lists" do
    # The same machine for both, the common case, named two ways.
    for {proxies, admins} <- [
          {["127.0.0.1"], ["127.0.0.1"]},
          {["127.0.0.0/8"], ["127.0.0.1"]},
          {["10.0.0.5"], ["10.0.0.0/24"]}
        ] do
      log =
        capture_log(fn ->
          Settings.warn(trusted_proxies: proxies, api_local_addr_ranges: admins)
        end)

      assert log =~ "TRUSTED_PROXIES and API_LOCAL_ADDR_RANGES"
    end
  end

  test "says nothing when the proxy and admin lists don't overlap" do
    log =
      capture_log(fn ->
        Settings.warn(trusted_proxies: ["10.0.0.0/24"], api_local_addr_ranges: ["192.0.2.1"])
      end)

    refute log =~ "both"
  end

  test "a production build refuses to start with a development email" do
    settings = Keyword.put(@valid, :dev_user_email, "dev@localhost")

    assert_raise RuntimeError, ~r/DEV_USER_EMAIL/, fn -> Settings.validate!(settings, :prod) end
    assert :ok = Settings.validate!(settings, :dev)
    assert :ok = Settings.validate!(@valid, :prod)
  end

  test "the app checks its settings before it starts" do
    old = Application.fetch_env!(:cloud_scheduler, :auth_email_header)
    Application.put_env(:cloud_scheduler, :auth_email_header, "remote-email")
    on_exit(fn -> Application.put_env(:cloud_scheduler, :auth_email_header, old) end)

    assert_raise RuntimeError, ~r/AUTH_EMAIL_HEADER/, fn ->
      CloudScheduler.Application.start(:normal, [])
    end
  end

  test "the email header must be one that live connections can see" do
    for name <- ["remote-email", "X-Forwarded-Email", ""] do
      settings = Keyword.put(@valid, :auth_email_header, name)

      assert_raise RuntimeError, ~r/AUTH_EMAIL_HEADER/, fn ->
        Settings.validate!(settings, :prod)
      end
    end
  end

  test "a mistyped setting for starts and stops is refused" do
    for {key, value} <- [
          power_actions: "on",
          default_run_minutes: 0,
          action_give_up_minutes: -1,
          sign_in_check_minutes: 0,
          sign_in_check_minutes: 1441,
          default_timezone: "London"
        ] do
      settings = Keyword.put(@valid, key, value)
      name = key |> to_string() |> String.upcase()
      assert_raise RuntimeError, ~r/#{name}/, fn -> Settings.validate!(settings, :prod) end
    end
  end

  test "a Slack token that can't be one stops the app, without showing it" do
    for bad <- [
          "xoxb-1-se\u200Bcret",
          "xoxb-1 secret",
          "xoxp-secret",
          "https://hooks.slack.com/secret"
        ] do
      settings = Keyword.put(@valid, :slack_bot_token, bad)

      error =
        assert_raise RuntimeError, ~r/SLACK_BOT_TOKEN/, fn ->
          Settings.validate!(settings, :prod)
        end

      refute error.message =~ "secret"
    end

    for good <- [nil, "xoxb-1-2-aB3"],
        do: assert(:ok = Settings.validate!(Keyword.put(@valid, :slack_bot_token, good), :prod))
  end

  test "networks must be ones that can be read, and never everyone" do
    for key <- [:api_local_addr_ranges, :trusted_proxies] do
      name = key |> to_string() |> String.upcase()

      for bad <- [
            "10.0.0.0/33",
            "10.0.0/8",
            "myserver",
            "::ffff:10.0.0.0/104",
            "10.0.0.0/8/8",
            "::/129",
            "0.0.0.0/0",
            "::/0",
            ""
          ] do
        settings = Keyword.put(@valid, key, ["10.0.0.0/8", bad])
        assert_raise RuntimeError, ~r/#{name}/, fn -> Settings.validate!(settings, :prod) end
      end

      for good <- ["10.0.0.0/8", "10.0.0.1", "2001:db8::/32", "::1"],
          do: assert(:ok = Settings.validate!(Keyword.put(@valid, key, [good]), :prod))
    end
  end

  test "EVENT_LOG_DAYS is from 1 to 366, as on the Settings page" do
    for days <- [1, 366],
        do: assert(:ok = Settings.validate!(Keyword.put(@valid, :event_log_days, days), :prod))

    for days <- [0, 367] do
      assert_raise RuntimeError, ~r/EVENT_LOG_DAYS/, fn ->
        Settings.validate!(Keyword.put(@valid, :event_log_days, days), :prod)
      end
    end
  end

  test "RUN_HISTORY_DAYS is from 1 to 366, as on the Settings page" do
    for days <- [1, 366],
        do: assert(:ok = Settings.validate!(Keyword.put(@valid, :run_history_days, days), :prod))

    for days <- [0, 367] do
      assert_raise RuntimeError, ~r/RUN_HISTORY_DAYS/, fn ->
        Settings.validate!(Keyword.put(@valid, :run_history_days, days), :prod)
      end
    end
  end

  test "MINUTES_FOR_TESTING is true or false" do
    settings = Keyword.put(@valid, :minutes_for_testing, "yes")

    assert_raise RuntimeError, ~r/MINUTES_FOR_TESTING/, fn ->
      Settings.validate!(settings, :prod)
    end

    assert :ok = Settings.validate!(Keyword.put(@valid, :minutes_for_testing, true), :prod)
  end

  test "S69 test users: TEST_USERS has emails, and needs a network to connect from" do
    settings = Keyword.merge(@valid, test_users: ["a@example.com"], api_local_addr_ranges: [])

    for env <- [:prod, :dev] do
      assert_raise RuntimeError, ~r/TEST_USERS.*API_LOCAL_ADDR_RANGES/s, fn ->
        Settings.validate!(settings, env)
      end
    end

    settings = Keyword.put(settings, :api_local_addr_ranges, ["192.0.2.0/24"])
    assert :ok = Settings.validate!(settings, :prod)

    for bad <- ["", "sam", "direct-admin@192.0.2.7", "a@example.com b@example.com"] do
      assert_raise RuntimeError, ~r/TEST_USERS/, fn ->
        Settings.validate!(Keyword.put(settings, :test_users, ["a@example.com", bad]), :prod)
      end
    end
  end

  test "S69 test users: a warning at start says that they are on" do
    old = Application.get_env(:cloud_scheduler, :test_users)
    on_exit(fn -> Application.put_env(:cloud_scheduler, :test_users, old) end)
    Application.put_env(:cloud_scheduler, :test_users, [])
    assert ExUnit.CaptureLog.capture_log(&Settings.warn/0) == ""
    Application.put_env(:cloud_scheduler, :test_users, ["a@example.com"])
    assert ExUnit.CaptureLog.capture_log(&Settings.warn/0) =~ "TEST_USERS is set"
  end

  test "EVENT_QUEUE_ARNS has ARNs of SQS queues" do
    good = "arn:aws:sqs:eu-west-2:333333333333:scheduler"

    for bad <- [
          "https://sqs.eu-west-2.amazonaws.com/333333333333/scheduler",
          "arn:aws:sns:eu-west-2:333333333333:scheduler",
          "scheduler",
          ""
        ] do
      settings = Keyword.put(@valid, :event_queue_arns, [good, bad])

      assert_raise RuntimeError, ~r/EVENT_QUEUE_ARNS/, fn ->
        Settings.validate!(settings, :prod)
      end
    end

    assert :ok = Settings.validate!(Keyword.put(@valid, :event_queue_arns, [good]), :prod)
  end
end
