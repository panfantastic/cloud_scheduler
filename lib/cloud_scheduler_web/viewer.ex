defmodule CloudSchedulerWeb.Viewer do
  @moduledoc """
  Assigns the viewer's time zone, which the browser sends when a page connects.
  Until then it is the default one.
  """

  alias CloudScheduler.{Clock, Settings}
  alias Phoenix.{Component, LiveView}

  def on_mount(:default, _params, _session, socket) do
    params = (LiveView.connected?(socket) && LiveView.get_connect_params(socket)) || %{}
    zone = params["timezone"]
    known? = is_binary(zone) and match?({:ok, _}, DateTime.now(zone))
    zone = if known?, do: zone, else: Settings.default_timezone()

    {:cont, Component.assign(socket, timezone: zone, now: Clock.now())}
  end

  @doc "Sends `:minute` every minute, because pages show times such as \"today\"."
  def every_minute, do: :timer.send_interval(60_000, :minute)

  @doc "An ID from the address, or nil when that holds something else."
  def id(id) when is_binary(id) and id != "", do: id
  def id(_missing), do: nil
end
