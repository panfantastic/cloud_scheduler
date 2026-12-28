defmodule CloudSchedulerWeb.Upgrade do
  @moduledoc """
  A tab that is open while the app is upgraded connects to the new one by itself, but
  keeps the old stylesheet and scripts. This loads its page again.
  """

  alias Phoenix.LiveView

  def on_mount(:default, _params, _session, socket) do
    if LiveView.connected?(socket) and LiveView.static_changed?(socket),
      do: {:cont, LiveView.attach_hook(socket, :upgrade, :handle_params, &load_again/3)},
      else: {:cont, socket}
  end

  defp load_again(_params, url, socket) do
    path = %URI{URI.parse(url) | scheme: nil, host: nil, port: nil, authority: nil}
    {:halt, LiveView.redirect(socket, to: URI.to_string(path))}
  end
end
