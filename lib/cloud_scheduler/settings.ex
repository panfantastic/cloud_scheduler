defmodule CloudScheduler.Settings do
  @moduledoc "The app's settings, and a check at start for any that would make it unsafe."

  alias CloudScheduler.Accounts.DirectAdmin
  alias CloudScheduler.Inventory.ListLayout
  alias CloudScheduler.Network

  require Logger

  @build_env Mix.env()

  @days [:event_log_days, :run_history_days]
  @at_least_1 [
    :quiet_poll_minutes,
    :full_poll_minutes,
    :default_run_minutes,
    :warn_minutes,
    :action_first_wait_minutes,
    :action_give_up_minutes
  ]

  def managed_tag_key, do: fetch!(:managed_tag_key)
  def managed_tag_values, do: Enum.map(fetch!(:managed_tag_values), &String.downcase/1)
  def quiet_poll_minutes, do: fetch!(:quiet_poll_minutes)
  def full_poll_minutes, do: fetch!(:full_poll_minutes)

  @doc "Central queues. An account's own queue is set with the account."
  def event_queue_arns, do: fetch!(:event_queue_arns)

  def default_run_minutes, do: fetch!(:default_run_minutes)
  def default_timezone, do: fetch!(:default_timezone)

  @doc "Whether the Manage panel offers minutes in place of hours."
  def minutes_for_testing?, do: fetch!(:minutes_for_testing)

  def action_first_wait_minutes, do: fetch!(:action_first_wait_minutes)
  def action_give_up_minutes, do: fetch!(:action_give_up_minutes)

  @doc "For how many days an event stays in its account's log after it last came."
  def event_log_days, do: fetch!(:event_log_days)

  @doc "For how many days a run stays in its instance's history after it ended."
  def run_history_days, do: fetch!(:run_history_days)

  @doc "The address and port of the metrics, or nil if nobody wants them."
  def metrics, do: fetch!(:metrics)

  @doc "How the instances list is arranged. Only the Settings page changes it."
  def list_layout, do: fetch!(:list_layout) || %ListLayout{}

  def warn_minutes, do: fetch!(:warn_minutes)

  @doc "Nil when there is no Slack, and then there are no warnings."
  def slack_bot_token, do: fetch!(:slack_bot_token)

  @doc "The channel for the alerts of every account, or nil. Only the Settings page changes it."
  def default_slack_channel, do: fetch!(:default_slack_channel)

  @doc """
  The key of the tag that names an instance's own channel, or nil. Only the Settings page
  changes it.
  """
  def channel_tag_key, do: fetch!(:channel_tag_key)

  @doc """
  The key of the tag that keeps an instance's alerts out of the channels, or nil. Only the
  Settings page changes it.
  """
  def silence_tag_key, do: fetch!(:silence_tag_key)

  @doc "How long Slack may take to answer about one alert."
  def warn_limit_ms, do: fetch!(:warn_limit_ms)

  @doc "How long parts of sending an alert wait, in milliseconds."
  def alert_ms(part), do: Map.fetch!(fetch!(:alert_ms), part)

  @doc "How long alerts wait for the first poll, which can find that an instance is off."
  def first_poll_limit_ms, do: fetch!(:first_poll_limit_ms)

  @doc "Unless this is true, starts and stops are only logged."
  def power_actions_live?, do: fetch!(:power_actions) == :live

  @doc "Whether this person may see and edit the accounts. SPEC.md, section 7."
  def account_admin?(email) do
    DirectAdmin.email?(email) or
      String.downcase(email) in Enum.map(fetch!(:account_admin_emails), &String.downcase/1)
  end

  def auth_email_header, do: fetch!(:auth_email_header)

  @doc "How often an open page asks whether the person is still signed in."
  def sign_in_check_minutes, do: fetch!(:sign_in_check_minutes)

  @doc "How long after that its connection ends, if no answer came through the sign-in proxy."
  def sign_in_check_grace_ms, do: fetch!(:sign_in_check_grace_ms)

  @doc "Networks whose email header counts."
  def trusted_proxies, do: fetch!(:trusted_proxies)

  @doc "Networks whose direct connections are admins."
  def api_local_addr_ranges, do: fetch!(:api_local_addr_ranges)

  @doc "People whom someone on an admin network can act as. SPEC.md, section 7."
  def test_users, do: Enum.map(fetch!(:test_users), &String.downcase/1)

  defp fetch!(key), do: Application.fetch_env!(:cloud_scheduler, key)

  @doc "Says in the log what is on that should only be on in a test copy, or looks wrong."
  def warn, do: warn(Application.get_all_env(:cloud_scheduler))

  @doc false
  def warn(settings) do
    if (settings[:test_users] || []) != [] do
      Logger.warning(
        "TEST_USERS is set, so this copy is for testing only. Everyone in " <>
          "API_LOCAL_ADDR_RANGES can act as these people, and nobody can sign in " <>
          "through the proxy. Unset it if this copy is for real use."
      )
    end

    # A proxy is checked for first, so an address in both lists is treated as the sign-in
    # proxy, never as a direct admin. If someone put it in API_LOCAL_ADDR_RANGES meaning to
    # be an admin there, that won't work, so say so. The common case is 127.0.0.1 when the
    # proxy runs on the same machine.
    case overlap(settings[:trusted_proxies] || [], settings[:api_local_addr_ranges] || []) do
      [] ->
        :ok

      shared ->
        Logger.warning(
          "These are in both TRUSTED_PROXIES and API_LOCAL_ADDR_RANGES: " <>
            "#{Enum.join(shared, ", ")}. A connection from there counts as the sign-in proxy, " <>
            "not as a direct admin, so nobody there is an admin by their address. Take it out " <>
            "of one list if that isn't what you mean."
        )
    end

    :ok
  end

  defp overlap(proxies, admins) do
    from_admins = for a <- admins, base_in?(a, proxies), do: a
    from_proxies = for p <- proxies, base_in?(p, admins), do: p
    Enum.uniq(from_admins ++ from_proxies)
  end

  defp base_in?(_text, []), do: false

  defp base_in?(text, others) do
    case Network.parse(text) do
      {:ok, {ip, _prefix}} -> Network.member?(ip, others)
      :error -> false
    end
  end

  def validate!, do: validate!(Application.get_all_env(:cloud_scheduler), @build_env)

  @doc false
  def validate!(settings, build_env) do
    header = settings[:auth_email_header]

    if build_env == :prod and settings[:dev_user_email] != nil do
      raise "DEV_USER_EMAIL is set, which would sign everyone in as that person. " <>
              "It is only for development. Unset it and start again."
    end

    # Phoenix shows live connections only the headers that start with "x-".
    unless header =~ ~r/^x-[a-z0-9-]+$/ do
      raise "AUTH_EMAIL_HEADER must be a lower-case header name that starts with \"x-\", " <>
              "such as x-forwarded-email. Got: #{inspect(header)}"
    end

    for {:power_actions, value} <- settings, value not in [:live, :dry_run] do
      raise "POWER_ACTIONS must be live or dry_run. Got: #{inspect(value)}"
    end

    for {:minutes_for_testing, value} <- settings, not is_boolean(value) do
      raise "MINUTES_FOR_TESTING must be true or false. Got: #{inspect(value)}"
    end

    for arn <- settings[:event_queue_arns] || [],
        not (arn =~ ~r/\Aarn:aws[a-z-]*:sqs:[a-z0-9-]+:[0-9]{12}:[A-Za-z0-9_-]+(\.fifo)?\z/) do
      raise "EVENT_QUEUE_ARNS must be ARNs of SQS queues, with commas between, such as " <>
              "arn:aws:sqs:eu-west-1:123456789012:instance-scheduler. Got: #{inspect(arn)}"
    end

    token = settings[:slack_bot_token]

    unless token == nil or token =~ ~r/\Axoxb-[A-Za-z0-9-]+\z/ do
      raise "SLACK_BOT_TOKEN isn't a bot token. It starts with \"xoxb-\" and has only letters, " <>
              "digits and hyphens. Copy it again from the Slack app's OAuth & Permissions page."
    end

    for key <- [:trusted_proxies, :api_local_addr_ranges],
        text <- settings[key] || [],
        Network.parse(text) == :error do
      raise "#{key |> to_string() |> String.upcase()} must be addresses or networks such as " <>
              "192.0.2.0/24, with commas between, and not one that means everyone. " <>
              "Got: #{inspect(text)}"
    end

    test_users = settings[:test_users] || []

    for email <- test_users,
        not (email =~ ~r/\A[^\s@,]+@[^\s@,]+\z/) or DirectAdmin.email?(email) do
      raise "TEST_USERS must be email addresses, with commas between. Got: #{inspect(email)}"
    end

    if test_users != [] and settings[:api_local_addr_ranges] in [nil, []] do
      raise "TEST_USERS is set, but it only works for people who connect straight from an " <>
              "API_LOCAL_ADDR_RANGES network, and there is none. Unset TEST_USERS, or for a " <>
              "test copy, set API_LOCAL_ADDR_RANGES too."
    end

    for {:default_timezone, zone} <- settings, not match?({:ok, _}, DateTime.now(zone)) do
      raise "DEFAULT_TIMEZONE must be a time zone such as Europe/London. Got: #{inspect(zone)}"
    end

    for {key, days} <- settings, key in @days, days not in 1..366 do
      raise "#{key |> to_string() |> String.upcase()} must be from 1 to 366. Got: #{days}"
    end

    # The browser's timer can't wait much longer than that, and then asks all the time.
    for {:sign_in_check_minutes, value} <- settings, value not in 1..1440 do
      raise "SIGN_IN_CHECK_MINUTES must be from 1 to 1440, which is a day. Got: #{value}"
    end

    for {key, value} <- settings, key in @at_least_1, value < 1 do
      raise "#{key |> to_string() |> String.upcase()} must be at least 1. Got: #{value}"
    end

    :ok
  end
end
