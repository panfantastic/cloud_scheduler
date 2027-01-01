defmodule CloudScheduler.Notifier.Turns do
  @moduledoc """
  Slack takes about one message a second for each channel. Once it has said that there are too
  many, those that wait for the same channel get a turn each, so that they don't all try
  again at the same moment.

  https://docs.slack.dev/apis/web-api/rate-limits
  """
  use Agent

  alias CloudScheduler.Settings

  def start_link(_opts), do: Agent.start_link(fn -> %{} end, name: __MODULE__)

  @doc "Milliseconds until the next free turn of `target`, which is at least `ms` away."
  def wait(target, ms) do
    now = System.monotonic_time(:millisecond)
    apart = Settings.alert_ms(:turn)

    Agent.get_and_update(__MODULE__, fn turns ->
      turn = max(now + ms, Map.get(turns, target, now) + apart)
      turns = turns |> Map.reject(fn {_target, at} -> at < now end) |> Map.put(target, turn)
      {turn - now, turns}
    end)
  end
end
