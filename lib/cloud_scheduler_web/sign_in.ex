defmodule CloudSchedulerWeb.SignIn do
  @moduledoc """
  Signs people in from the email header that oauth2-proxy adds. A request without
  one gets a 401. Someone who connects straight from an admin network needs none, and
  is known by their address, or is the test user they chose. See `CloudSchedulerWeb.TestUsers`.

  `CloudSchedulerWeb.Gate` says which of the two a connection is.

  Pages, the API and unknown paths go through the plug, which is in the endpoint.
  A LiveView's connection doesn't, so `on_mount/4` does the same again there.
  """

  @behaviour Plug

  import Plug.Conn

  alias CloudScheduler.{Accounts, Settings}
  alias CloudScheduler.Accounts.DirectAdmin
  alias CloudSchedulerWeb.{Gate, TestUsers}
  alias Phoenix.Component
  alias Phoenix.LiveView

  @impl Plug
  def init(opts), do: opts

  @impl Plug
  def call(conn, _opts) do
    conn = fetch_session(conn)
    peer = get_peer_data(conn)

    case sign_in(peer, conn.req_headers, get_session(conn)) do
      {:ok, user} ->
        conn
        |> assign(:current_user, user)
        |> assign(:sign_in_check, Gate.connection(peer, conn.req_headers) == :proxy)
        |> Ash.PlugHelpers.set_actor(user)

      :error ->
        unauthorized(conn)
    end
  end

  def on_mount(:default, _params, session, socket) do
    peer = LiveView.get_connect_info(socket, :peer_data)

    case sign_in(peer, LiveView.get_connect_info(socket, :x_headers) || [], session) do
      {:ok, user} -> {:cont, Component.assign(socket, :current_user, user)}
      # Loading the page again shows the error.
      :error -> {:halt, LiveView.redirect(socket, to: "/")}
    end
  end

  # Runs after `:default`, and stops anyone who may not see the accounts.
  def on_mount({:account_admin, path}, _params, _session, socket) do
    cond do
      Settings.account_admin?(socket.assigns.current_user.email) -> {:cont, socket}
      # Loading the page again shows the 403.
      LiveView.connected?(socket) -> {:halt, LiveView.redirect(socket, to: path)}
      true -> raise CloudSchedulerWeb.AccountsForbidden
    end
  end

  defp sign_in(peer, headers, session) do
    with {:ok, email} <- who(Gate.connection(peer, headers), headers, session),
         {:ok, user} <- Accounts.sign_in(email) do
      {:ok, user}
    else
      :error -> :error
      {:error, %Ash.Error.Invalid{}} -> :error
      {:error, error} -> raise error
    end
  end

  @doc "The person whom the sign-in proxy named, in lower case. Only for what came through it."
  def proxy_email(headers) do
    with {:ok, email} <- who(:proxy, headers, nil), do: {:ok, String.downcase(email)}
  end

  defp who({:direct, address}, _headers, session),
    do: {:ok, TestUsers.chosen(session) || DirectAdmin.email(address)}

  defp who({:refused, _why}, _headers, _session), do: :error

  defp who(:proxy, headers, _session) do
    with {:ok, email} <- email(headers) do
      if DirectAdmin.email?(email), do: :error, else: {:ok, email}
    end
  end

  defp email(headers) do
    case for({name, value} <- headers, name == header_name(), do: value) do
      [email] -> {:ok, email}
      [] -> dev_email()
      # Two headers mean that someone else added one.
      _several -> :error
    end
  end

  # Only for connections from TRUSTED_PROXIES. Always nil in production, which `CloudScheduler.Settings` checks.
  defp dev_email do
    case Application.fetch_env!(:cloud_scheduler, :dev_user_email) do
      nil -> :error
      email -> {:ok, email}
    end
  end

  defp header_name, do: Settings.auth_email_header()

  defp unauthorized(conn) do
    Gate.error(
      conn,
      401,
      "Unauthorized",
      "Not signed in: the request has no usable email in its #{header_name()} header. " <>
        "Open the app through its sign-in proxy."
    )
  end
end

defmodule CloudSchedulerWeb.AccountsForbidden do
  @moduledoc "Someone who isn't in `ACCOUNT_ADMIN_EMAILS` opened the accounts or the settings."
  defexception message: "Only some people can see accounts and settings.", plug_status: 403
end
