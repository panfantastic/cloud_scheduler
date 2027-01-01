import Config

# Configure your database
#
# To run the tests in parts side by side, each with a database and a port of its own, use
# `mix test --partitions` with MIX_TEST_PARTITION. Run `mix help test` for more information.
partition = System.get_env("MIX_TEST_PARTITION", "")

config :cloud_scheduler, CloudScheduler.Repo,
  database: Path.expand("../cloud_scheduler_test#{partition}.db", __DIR__),
  pool: Ecto.Adapters.SQL.Sandbox

# The browser tests need a running server.
config :cloud_scheduler, CloudSchedulerWeb.Endpoint,
  http: [
    ip: {127, 0, 0, 1},
    port:
      String.to_integer(System.get_env("TEST_PORT", "4002")) + String.to_integer("0#{partition}")
  ],
  secret_key_base: "wF6UISLLYg7ScGt+OqNSDnoERb/sPC8glSHLx0Rv4BXGb9RJd3WESQko+cGRVVp0",
  server: true

# Fakes, so that tests never call AWS or Slack or wait for real time
config :cloud_scheduler,
  clock: CloudScheduler.FakeClock,
  provider: CloudScheduler.FakeProvider,
  event_source: CloudScheduler.FakeEventSource,
  notifier: CloudScheduler.FakeNotifier,
  aws_credentials: &CloudScheduler.FakeAwsHttp.own_credentials/0,
  aws_http_client: {CloudScheduler.FakeAwsHttp, []},
  slack_bot_token: "xoxb-test",
  slack_http_client: {CloudScheduler.FakeSlackHttp, []},
  power_actions: :live,
  alert_ms: %{turn: 1, save_again: 10, gather: 0, look_again: 60_000},
  first_poll_limit_ms: 50,
  account_admin_emails: ["sam@example.com"],
  ticker: false

# Browser tests
config :phoenix_test,
  otp_app: :cloud_scheduler,
  playwright: [
    browser_pools: [[id: :default_pool, size: 1]],
    browser_launch_timeout: 10_000,
    screenshot_dir: "tmp/screenshots",
    timeout: 5_000
  ]

# Print only warnings and errors during test
config :logger, level: :warning

# Initialize plugs at runtime for faster test compilation
config :phoenix, :plug_init_mode, :runtime

# Enable helpful, but potentially expensive runtime checks
config :phoenix_live_view,
  enable_expensive_runtime_checks: true

# Sort query params output of verified routes for robust url comparisons
config :phoenix,
  sort_verified_routes_query_params: true
