defmodule CloudSchedulerWeb.AlertWordsTest do
  use ExUnit.Case, async: true

  alias CloudSchedulerWeb.AlertWords

  doctest AlertWords

  test "S99 the controls never name the service that carries the messages" do
    for {error, words} <- [
          {"There is no Slack channel for this instance",
           "There is no channel for this instance"},
          {"The app had a problem (ops)", "The app had a problem (ops)"},
          {"Slack: HTTP status 500 (ops), and ratelimited (dev)",
           "HTTP status 500 (ops), and ratelimited (dev)"},
          {"lookup of slack.com failed", "lookup of the message service failed"},
          {"Slack is busy", "the message service is busy"},
          {"Slack: is_archived (slack-alerts)", "is_archived (slack-alerts)"}
        ],
        do: assert(AlertWords.plain(error) == words)
  end
end
