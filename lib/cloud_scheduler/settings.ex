defmodule CloudScheduler.Settings do
  @moduledoc "The app's settings, and a check at start for any that would make it unsafe."

  alias CloudScheduler.Accounts.DirectAdmin
  alias CloudScheduler.Network

  @build_env Mix.env()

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

  def warn_minutes, do: fetch!(:warn_minutes)

  @doc "Nil when there is no Slack, and then there are no warnings."
  def slack_bot_token, do: fetch!(:slack_bot_token)

  @doc "How long all the warnings of one tick may take together."
  def warn_limit_ms, do: fetch!(:warn_limit_ms)

  @doc "Unless this is true, starts and stops are only logged."
  def power_actions_live?, do: fetch!(:power_actions) == :live

  @doc "Whether this person may see and edit the accounts. SPEC.md, section 7."
  def account_admin?(email) do
    DirectAdmin.email?(email) or
      String.downcase(email) in Enum.map(fetch!(:account_admin_emails), &String.downcase/1)
  end

  def auth_email_header, do: fetch!(:auth_email_header)

  @doc "Networks whose email header counts."
  def trusted_proxies, do: fetch!(:trusted_proxies)

  @doc "Networks whose direct connections are admins."
  def api_local_addr_ranges, do: fetch!(:api_local_addr_ranges)

  defp fetch!(key), do: Application.fetch_env!(:cloud_scheduler, key)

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

    for {:default_timezone, zone} <- settings, not match?({:ok, _}, DateTime.now(zone)) do
      raise "DEFAULT_TIMEZONE must be a time zone such as Europe/London. Got: #{inspect(zone)}"
    end

    for {:event_log_days, days} <- settings, days not in 1..366 do
      raise "EVENT_LOG_DAYS must be from 1 to 366. Got: #{days}"
    end

    for {key, value} <- settings, key in @at_least_1, value < 1 do
      raise "#{key |> to_string() |> String.upcase()} must be at least 1. Got: #{value}"
    end

    :ok
  end
end
