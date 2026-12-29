defmodule CloudSchedulerWeb.Health do
  @moduledoc """
  `GET /health` says whether the app works, and its version, to programs on the same
  machine only. The installer waits for it. SPEC.md, section 7.

  The endpoint starts after everything else, so an answer means that the rest is up.
  """

  import Plug.Conn

  require Logger

  alias CloudScheduler.Repo

  @doc "Whether this is that request. Any other for the same path has to sign in."
  def asked?(%{method: "GET", path_info: ["health"]} = conn) do
    # A connection to oneself has the same address at both ends. One that a proxy on this
    # machine passes on has too, but also a proxy's headers.
    get_peer_data(conn).address == get_sock_data(conn).address and
      not CloudSchedulerWeb.Gate.proxied?(conn.req_headers)
  end

  def asked?(_conn), do: false

  def answer(conn) do
    # A table of the app's own, because SQLite answers "SELECT 1" without opening the file.
    {status, body} =
      case Repo.query("SELECT count(*) FROM cloud_accounts") do
        {:ok, _result} ->
          {200, "ok #{Application.spec(:cloud_scheduler, :vsn)}"}

        {:error, error} ->
          Logger.error("The database can't be read: #{Exception.message(error)}")
          {503, "The database can't be read. The log says why."}
      end

    conn
    |> put_resp_header("cache-control", "no-store")
    |> put_resp_content_type("text/plain")
    |> send_resp(status, body <> "\n")
    |> halt()
  end
end
