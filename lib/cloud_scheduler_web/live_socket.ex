defmodule CloudSchedulerWeb.LiveSocket do
  @moduledoc """
  The live connection of a page. SPEC.md, section 7.

  The sign-in proxy only sees a connection when it opens. So one that came through it ends
  2 minutes after `SIGN_IN_CHECK_MINUTES`, whatever the browser does. A page asks for
  `/signed-in` when those minutes have passed (`assets/js/sign_in_check.js`). That request does go through the proxy, and if
  it arrives here with the same person's email, their connection gets a new limit.
  """

  use Phoenix.LiveView.Socket

  alias CloudScheduler.Settings
  alias CloudSchedulerWeb.{Gate, SignIn}

  @registry __MODULE__.Registry

  defoverridable init: 1, handle_info: 2

  @doc "What the application starts before the endpoint."
  def registry, do: {Registry, keys: :duplicate, name: @registry}

  def connect(params, socket, _connect_info), do: {:ok, assign(socket, :page, params["page"])}

  # In the process that holds the connection, as `connect/3` may not be.
  def init({state, socket}) do
    %{peer_data: peer, x_headers: headers} = socket.private.connect_info

    case Gate.connection(peer, headers) do
      {:direct, _address} ->
        super({state, socket})

      _proxy ->
        with {:ok, email} <- SignIn.proxy_email(headers),
             do: Registry.register(@registry, {email, socket.assigns.page}, nil)

        super({state, limit(socket)})
    end
  end

  def handle_info(:still_signed_in, {state, socket}), do: {:ok, {state, limit(socket)}}

  # "Restart" makes the page connect again at once, through the proxy. After "disconnected" it
  # would load again, and lose what was typed.
  def handle_info({:timeout, timer, :sign_in}, {_, %{assigns: %{timer: timer}}} = state),
    do: {:stop, {:shutdown, :restart}, state}

  def handle_info(message, state), do: super(message, state)

  defp limit(socket) do
    if timer = socket.assigns[:timer], do: :erlang.cancel_timer(timer)
    assign(socket, :timer, :erlang.start_timer(limit_ms(), self(), :sign_in))
  end

  @doc "How long after its last request a page asks again."
  def check_ms, do: round(Settings.sign_in_check_minutes() * 60_000)

  @doc "How long a connection through the sign-in proxy lasts, unless its page has asked."
  def limit_ms, do: check_ms() + Settings.sign_in_check_grace_ms()

  @doc "Gives a page's connections a new limit, if they are this person's."
  def still_signed_in(email, page) do
    for {pid, _} <- Registry.lookup(@registry, {email, page}), do: send(pid, :still_signed_in)
    :ok
  end
end

defmodule CloudSchedulerWeb.SignedIn do
  @moduledoc "`GET /signed-in`, which only answers someone who is. See `CloudSchedulerWeb.LiveSocket`."
  use CloudSchedulerWeb, :controller

  alias CloudSchedulerWeb.{Gate, LiveSocket, SignIn}

  def show(conn, params) do
    with :proxy <- Gate.connection(get_peer_data(conn), conn.req_headers),
         {:ok, email} <- SignIn.proxy_email(conn.req_headers),
         do: LiveSocket.still_signed_in(email, params["page"])

    send_resp(conn, 204, "")
  end
end
