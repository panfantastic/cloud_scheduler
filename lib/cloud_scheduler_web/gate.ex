defmodule CloudSchedulerWeb.Gate do
  @moduledoc """
  Decides from the address of a connection whether it may use the app, and how. It is
  either the sign-in proxy (`TRUSTED_PROXIES`), a direct admin (`API_LOCAL_ADDR_RANGES`) or
  refused. SPEC.md, section 7.

  It wraps the whole endpoint, so nothing is served before it: no live connection,
  static file, development tool or error page. Only `CloudSchedulerWeb.Health` comes first,
  and it only answers this machine.
  """

  import Plug.Conn

  require Logger

  alias CloudScheduler.{Network, Settings}

  @testing "This copy of the app is for testing only, because TEST_USERS is set, so nobody can " <>
             "sign in. Whoever runs the app can unset it and start the app again."

  defmacro __before_compile__(_env) do
    quote do
      defoverridable call: 2

      def call(conn, opts) do
        if CloudSchedulerWeb.Health.asked?(conn) do
          CloudSchedulerWeb.Health.answer(conn)
        else
          case CloudSchedulerWeb.Gate.check(conn) do
            :ok -> super(conn, opts)
            {:refused, why} -> CloudSchedulerWeb.Gate.refuse(conn, why)
          end
        end
      end
    end
  end

  @doc """
  Who is at the other end: `:proxy`, `{:direct, address}` or `{:refused, why}`.
  """
  def connection(peer, headers) do
    ip = peer && peer.address
    address = Network.to_text(ip)

    cond do
      # First, so that a proxy inside an admin network makes nobody an admin.
      Network.member?(ip, Settings.trusted_proxies()) ->
        if Settings.test_users() == [], do: :proxy, else: {:refused, @testing}

      not Network.member?(ip, Settings.api_local_addr_ranges()) ->
        {:refused,
         "You are connecting from #{address}, which may not use this app. " <>
           "If it should, ask support to add it."}

      proxied?(headers) ->
        {:refused,
         "This came through a proxy at #{address}. If that is the sign-in proxy, " <>
           "add its address to TRUSTED_PROXIES."}

      true ->
        {:direct, address}
    end
  end

  @doc false
  def check(conn) do
    case connection(get_peer_data(conn), conn.req_headers) do
      :proxy -> check_origin(conn, &public_origin?/1)
      {:direct, _address} -> check_website(conn)
      refused -> refused
    end
  end

  # A direct admin has no password or cookie to steal, so any website they visit
  # could use their access. It can't fake these two headers.
  defp check_website(conn) do
    if own_host?(conn.host),
      do: check_origin(conn, &same_site?(&1, conn)),
      else:
        {:refused, "Open the app by its IP address instead of the name #{inspect(conn.host)}."}
  end

  # Live connections come through here too, so Phoenix's own check of them is off.
  defp check_origin(conn, allowed?) do
    if conn |> get_req_header("origin") |> Enum.all?(allowed?),
      do: :ok,
      else:
        {:refused,
         "Another website sent this request. Open the app in its own tab and try again."}
  end

  defp same_site?(origin, conn) do
    uri = URI.parse(origin)

    uri.host != nil and bare(uri.host) == bare(conn.host) and uri.port == conn.port and
      uri.scheme == to_string(conn.scheme)
  end

  # The proxy may have changed the host and port, so this goes by PUBLIC_URL.
  defp public_origin?(origin) do
    case URI.parse(origin).host do
      nil ->
        false

      host ->
        host = bare(host)
        host == public_host() or (public_host() == "localhost" and host in ["127.0.0.1", "::1"])
    end
  end

  # A stranger can point a name of their own at the app's address, but not one without
  # dots, and an IP address is no name at all.
  defp own_host?(host) do
    host = bare(host)

    host == public_host() or not String.contains?(host, [".", ":"]) or
      match?({:ok, _}, host |> String.to_charlist() |> :inet.parse_strict_address())
  end

  defp public_host, do: CloudSchedulerWeb.Endpoint.host() |> bare()

  defp bare(host),
    do: host |> String.downcase() |> String.trim_leading("[") |> String.trim_trailing("]")

  @doc "Whether a proxy has added headers of its own."
  def proxied?(headers), do: Enum.any?(headers, fn {name, _value} -> proxy_header?(name) end)

  defp proxy_header?(name) do
    name in ["forwarded", "via", "x-real-ip", Settings.auth_email_header()] or
      String.starts_with?(name, ["x-forwarded-", "x-auth-request-"])
  end

  @doc false
  def refuse(conn, why) do
    Logger.warning("Refused a request. #{why}")
    error(conn, 403, "Forbidden", why)
  end

  @doc "Ends the request with an error, in the API's format for the API."
  def error(conn, status, title, detail) do
    {type, body} =
      case conn.path_info do
        ["api" | _] ->
          error = %{status: to_string(status), title: title, detail: detail}
          {"application/vnd.api+json", Jason.encode!(%{errors: [error]})}

        _ ->
          {"text/plain", detail}
      end

    conn |> put_resp_content_type(type) |> send_resp(status, body) |> halt()
  end
end
