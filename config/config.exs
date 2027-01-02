# This file is responsible for configuring your application
# and its dependencies with the aid of the Config module.
#
# This configuration file is loaded before any dependency and
# is restricted to this project.

# General application configuration
import Config

config :cloud_scheduler,
  ash_domains: [
    CloudScheduler.Accounts,
    CloudScheduler.Configuration,
    CloudScheduler.Inventory,
    CloudScheduler.Scheduling,
    CloudScheduler.Operations
  ],
  ecto_repos: [CloudScheduler.Repo],
  clock: CloudScheduler.Clock.System,
  auth_email_header: "x-forwarded-email",
  dev_user_email: nil,
  account_admin_emails: [],
  trusted_proxies: ["127.0.0.1", "::1"],
  api_local_addr_ranges: [],
  test_users: [],
  power_actions: :dry_run,
  minutes_for_testing: false,
  default_run_minutes: 180,
  default_timezone: "Europe/London",
  warn_minutes: 15,
  warn_limit_ms: 30_000,
  # Between two messages to a channel that is busy, before something is saved again, for what
  # ends together, and until one that failed is tried again while another waits.
  alert_ms: %{turn: 1_100, save_again: 5_000, gather: 200, look_again: 60_000},
  first_poll_limit_ms: 30_000,
  action_first_wait_minutes: 2,
  action_give_up_minutes: 15,
  managed_tag_key: "InstanceScheduler",
  managed_tag_values: ["true", "t", "yes", "y", "on", "1"],
  event_queue_arns: [],
  event_log_days: 30,
  run_history_days: 30,
  metrics: nil,
  # Only changed on the Settings page. Nil means as CloudScheduler.Inventory.ListLayout has it.
  list_layout: nil,
  # Only changed on the Settings page too.
  default_slack_channel: nil,
  channel_tag_key: nil,
  silence_tag_key: nil,
  quiet_poll_minutes: 7,
  full_poll_minutes: 60,
  sign_in_check_minutes: 15,
  # A browser can run the timers of a hidden tab a minute late.
  sign_in_check_grace_ms: 120_000,
  provider: CloudScheduler.AWS.EC2Provider,
  event_source: CloudScheduler.AWS.SQSEventSource,
  notifier: CloudScheduler.SlackNotifier,
  slack_bot_token: nil,
  slack_http_client:
    {AWS.HTTPClient.Finch, [finch_name: CloudScheduler.Finch, receive_timeout: 5_000]},
  aws_http_client: {AWS.HTTPClient.Finch, [finch_name: CloudScheduler.Finch]},
  generators: [timestamp_type: :utc_datetime, binary_id: true]

# What Ash's installer sets for new apps:
# https://hexdocs.pm/ash/backwards-compatibility-config.html
config :ash,
  allow_forbidden_field_for_relationships_by_default: true,
  include_embedded_source_by_default?: false,
  show_keysets_for_all_actions?: false,
  default_page_type: :keyset,
  policies: [no_filter_static_forbidden_reads?: false],
  keep_read_action_loads_when_loading?: false,
  default_actions_require_atomic?: true,
  read_action_after_action_hooks_in_order?: true,
  bulk_actions_default_to_errors?: true,
  transaction_rollback_on_error?: true,
  redact_sensitive_values_in_errors?: true,
  default_string_length_count: :codepoints,
  infer_generic_action_reactors?: false,
  many_to_many_destroy_destination_on_match?: true

# Comes with the library. The app never downloads a newer one: update the library.
config :elixir, :time_zone_database, Tz.TimeZoneDatabase

# SQLite has one writer, so one connection. `busy_timeout` must stay above
# `timeout`: https://ash-sqlite.hexdocs.pm/transactions.md
config :cloud_scheduler, CloudScheduler.Repo,
  pool_size: 1,
  timeout: 15_000,
  busy_timeout: 16_000

# The JSON API's content type
config :mime,
  extensions: %{"json" => "application/vnd.api+json"},
  types: %{"application/vnd.api+json" => ["json"]}

# Configure the endpoint
config :cloud_scheduler, CloudSchedulerWeb.Endpoint,
  url: [host: "localhost"],
  adapter: Bandit.PhoenixAdapter,
  # CloudSchedulerWeb.Gate checks it for every request, live connections included.
  check_origin: false,
  render_errors: [
    formats: [html: CloudSchedulerWeb.ErrorHTML, json: CloudSchedulerWeb.ErrorJSON],
    layout: false
  ],
  pubsub_server: CloudScheduler.PubSub,
  live_view: [signing_salt: "ZxzHcF2F"]

# Configure LiveView
config :phoenix_live_view,
  # the attribute set on all root tags. Used for Phoenix.LiveView.ColocatedCSS.
  root_tag_attribute: "phx-r"

# Configure esbuild (the version is required)
config :esbuild,
  version: "0.25.4",
  cloud_scheduler: [
    args:
      ~w(js/app.js --bundle --target=es2022 --outdir=../priv/static/assets/js --external:/fonts/* --external:/images/* --alias:@=.),
    cd: Path.expand("../assets", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure tailwind (the version is required)
config :tailwind,
  version: "4.3.3",
  cloud_scheduler: [
    args: ~w(
      --input=assets/css/app.css
      --output=priv/static/assets/css/app.css
    ),
    cd: Path.expand("..", __DIR__),
    env: %{"NODE_PATH" => [Path.expand("../deps", __DIR__), Mix.Project.build_path()]}
  ]

# Configure Elixir's Logger
config :logger, :default_formatter,
  format: "$time $metadata[$level] $message\n",
  metadata: [:request_id]

# Use Jason for JSON parsing in Phoenix
config :phoenix, :json_library, Jason

# Import environment specific config. This must remain at the bottom
# of this file so it overrides the configuration defined above.
import_config "#{config_env()}.exs"
