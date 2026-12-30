defmodule CloudSchedulerWeb.MetricsServer do
  @moduledoc """
  `GET /metrics` for Prometheus or Alloy, on an address and port of its own
  (`METRICS_LISTEN_IP` and `METRICS_PORT`). Nobody signs in there, so whoever can reach it
  can read it, and there is nothing else. SPEC.md, section 7.
  """

  @behaviour Plug

  import Plug.Conn

  require Logger

  alias CloudScheduler.Metrics

  def child_spec(address),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, [address]}, type: :supervisor}

  @doc "Without its port the app carries on, because stopping instances matters more."
  def start_link(address) do
    case Bandit.start_link([plug: __MODULE__, startup_log: false] ++ address) do
      {:ok, server} ->
        Logger.info("Metrics are at #{url(address)}")
        {:ok, server}

      {:error, reason} ->
        Logger.error(
          "There are no metrics, because the app can't use #{url(address)}: #{inspect(reason)}. " <>
            "Check METRICS_PORT and METRICS_LISTEN_IP, and start the app again."
        )

        :ignore
    end
  end

  defp url(address) do
    ip = address[:ip] |> :inet.ntoa() |> to_string()
    ip = if String.contains?(ip, ":"), do: "[#{ip}]", else: ip
    "http://#{ip}:#{address[:port]}/metrics"
  end

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(%{method: "GET", path_info: ["metrics"]} = conn, _opts) do
    text = Metrics.text()

    conn
    |> put_resp_header("content-type", "text/plain; version=0.0.4; charset=utf-8")
    |> put_resp_header("cache-control", "no-store")
    |> send_resp(200, text)
  rescue
    error ->
      Logger.error("Can't read the metrics: #{Exception.message(error)}")
      send_resp(conn, 503, "The metrics can't be read. The log says why.\n")
  end

  def call(conn, _opts), do: send_resp(conn, 404, "There is only /metrics here.\n")
end
