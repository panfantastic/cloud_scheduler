defmodule CloudSchedulerWeb.AlertWords do
  @moduledoc """
  Why an alert didn't arrive, for the controls of an instance. Those don't name the service
  that carries the messages, because there can be others later. SPEC.md, section 8.
  """

  @doc """
      iex> CloudSchedulerWeb.AlertWords.plain("Slack: channel_not_found (ops)")
      "channel_not_found (ops)"

      iex> CloudSchedulerWeb.AlertWords.plain("sam@example.com isn't on Slack")
      "sam@example.com wasn't found"

      iex> CloudSchedulerWeb.AlertWords.plain("Slack didn't answer in time")
      "there was no answer in time"
  """
  def plain(error) do
    error
    |> String.replace("Slack: ", "")
    |> String.replace("isn't on Slack", "wasn't found")
    |> String.replace("Slack didn't answer", "there was no answer")
    |> String.replace("no Slack channel", "no channel")
    |> String.replace(~r/(\w+\.)*slack\.com/i, "the message service")
    # Not in the name of a channel, such as "slack-alerts", or in an email.
    |> String.replace(~r/(?<![\w@.#-])slack(?![\w@.-])/i, "the message service")
  end
end
