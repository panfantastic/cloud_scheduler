import Config

# Read when the app starts, in every environment. Tests ignore the environment
# variables, so that they behave the same everywhere.

if System.get_env("PHX_SERVER") do
  config :cloud_scheduler, CloudSchedulerWeb.Endpoint, server: true
end

# Settings for this machine only, which git ignores. Real variables win over them.
local_env = Path.expand("../local.env", __DIR__)

if config_env() == :dev and File.exists?(local_env) do
  for line <- local_env |> File.read!() |> String.split("\n"),
      not String.starts_with?(line, "#"),
      [name, value] <- [String.split(line, "=", parts: 2)],
      System.get_env(name) == nil do
    System.put_env(name, String.trim(value))
  end
end

whole_number = fn name, value ->
  case value |> String.trim() |> Integer.parse() do
    {number, ""} -> number
    _ -> raise "#{name} must be a whole number. Got: #{inspect(value)}"
  end
end

# By default only this machine can connect.
address = fn name ->
  value = System.get_env(name, "127.0.0.1")

  case value |> String.to_charlist() |> :inet.parse_strict_address() do
    {:ok, ip} -> ip
    _ -> raise "#{name} must be an address such as 127.0.0.1. Got: #{inspect(value)}"
  end
end

if config_env() != :test do
  config :cloud_scheduler, CloudSchedulerWeb.Endpoint,
    http: [ip: address.("LISTEN_IP"), port: whole_number.("PORT", System.get_env("PORT", "4000"))]

  # An empty value means no metrics, as a missing one does.
  if (port = String.trim(System.get_env("METRICS_PORT", ""))) != "" do
    config :cloud_scheduler,
      metrics: [ip: address.("METRICS_LISTEN_IP"), port: whole_number.("METRICS_PORT", port)]
  end

  if header = System.get_env("AUTH_EMAIL_HEADER") do
    config :cloud_scheduler, auth_email_header: String.downcase(header)
  end

  if zone = System.get_env("DEFAULT_TIMEZONE") do
    config :cloud_scheduler, default_timezone: zone
  end

  if key = System.get_env("MANAGED_TAG_KEY") do
    config :cloud_scheduler, managed_tag_key: key
  end

  for {name, key} <- [
        {"MANAGED_TAG_VALUES", :managed_tag_values},
        {"EVENT_QUEUE_ARNS", :event_queue_arns},
        {"ACCOUNT_ADMIN_EMAILS", :account_admin_emails},
        {"TRUSTED_PROXIES", :trusted_proxies},
        {"API_LOCAL_ADDR_RANGES", :api_local_addr_ranges},
        {"TEST_USERS", :test_users}
      ],
      value = System.get_env(name) do
    config :cloud_scheduler, [
      {key, value |> String.split(",", trim: true) |> Enum.map(&String.trim/1)}
    ]
  end

  for {name, key} <- [
        {"QUIET_POLL_MINUTES", :quiet_poll_minutes},
        {"FULL_POLL_MINUTES", :full_poll_minutes},
        {"SIGN_IN_CHECK_MINUTES", :sign_in_check_minutes},
        {"DEFAULT_RUN_MINUTES", :default_run_minutes},
        {"WARN_MINUTES", :warn_minutes},
        {"ACTION_FIRST_WAIT_MINUTES", :action_first_wait_minutes},
        {"ACTION_GIVE_UP_MINUTES", :action_give_up_minutes},
        {"EVENT_LOG_DAYS", :event_log_days},
        {"RUN_HISTORY_DAYS", :run_history_days}
      ],
      value = System.get_env(name) do
    config :cloud_scheduler, [{key, whole_number.(name, value)}]
  end

  if value = System.get_env("MINUTES_FOR_TESTING") do
    config :cloud_scheduler,
      minutes_for_testing: Map.get(%{"true" => true, "false" => false}, value, value)
  end

  # Anything but these two stops the app from starting. See CloudScheduler.Settings.
  if value = System.get_env("POWER_ACTIONS") do
    power_actions = Map.get(%{"live" => :live, "dry_run" => :dry_run}, value, value)
    config :cloud_scheduler, power_actions: power_actions
  end

  # Production refuses to start with this set. See CloudScheduler.Settings.
  case System.get_env("DEV_USER_EMAIL") do
    nil -> :ok
    "" -> config :cloud_scheduler, dev_user_email: nil
    email -> config :cloud_scheduler, dev_user_email: email
  end
end

if config_env() == :dev do
  # Reload browser tabs when matching files change.
  config :cloud_scheduler, CloudSchedulerWeb.Endpoint,
    live_reload: [
      web_console_logger: true,
      patterns: [
        ~r"priv/static/(?!uploads/).*\.(js|css|png|jpeg|jpg|gif|svg)$",
        ~r"priv/gettext/.*\.po$",
        ~r"lib/cloud_scheduler_web/router\.ex$",
        ~r"lib/cloud_scheduler_web/(controllers|live|components)/.*\.(ex|heex)$"
      ]
    ]
end

if config_env() == :prod do
  required = fn name, hint ->
    System.get_env(name) || raise "environment variable #{name} is missing. #{hint}"
  end

  config :cloud_scheduler, CloudScheduler.Repo,
    database: required.("DATABASE_PATH", "For example: /var/lib/cloud_scheduler/app.db")

  # Whoever names a profile means that one, and nothing else is tried. Outside AWS, the
  # search for an EC2 role would only take time. docs/test-account.md
  if System.get_env("AWS_PROFILE") do
    config :aws_credentials, credential_providers: [:aws_credentials_file]
  end

  # An empty value means none, as a missing one does.
  if (token = String.trim(System.get_env("SLACK_BOT_TOKEN", ""))) != "" do
    config :cloud_scheduler, slack_bot_token: token
  end

  public_url =
    URI.parse(
      required.("PUBLIC_URL", "The address people open, such as https://scheduler.example.com")
    )

  config :cloud_scheduler, CloudSchedulerWeb.Endpoint,
    url: [scheme: public_url.scheme, host: public_url.host, port: public_url.port],
    # Only accept WebSocket (and other) connections whose Origin is the app's own address,
    # so a page on another site can't open a live socket to it. Checked against the URL above.
    check_origin: true,
    secret_key_base: required.("SECRET_KEY_BASE", "Make one with: mix phx.gen.secret")
end
