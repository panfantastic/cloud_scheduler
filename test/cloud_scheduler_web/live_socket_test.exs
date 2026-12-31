defmodule CloudSchedulerWeb.LiveSocketTest do
  @moduledoc "The browser's part of S91 is in test/browser/sign_in_check_test.exs."
  use CloudSchedulerWeb.ConnCase

  alias CloudSchedulerWeb.LiveSocket

  @moduletag :capture_log

  @page "0123456789abcdef"

  # A connection, with this process in the place of the one that holds it.
  defp open(email, page \\ @page, peer \\ {127, 0, 0, 1}) do
    info = %{
      peer_data: %{address: peer, port: 1, ssl_cert: nil},
      x_headers: if(email, do: [{"x-forwarded-email", email}], else: []),
      session: nil
    }

    {:ok, state} =
      LiveSocket.connect(%{
        endpoint: CloudSchedulerWeb.Endpoint,
        options: [
          serializer: [{Phoenix.Socket.V2.JSONSerializer, "~> 2.0.0"}],
          max_parse_heap_size: :infinity
        ],
        transport: :websocket,
        params: %{"vsn" => "2.0.0", "page" => page},
        connect_info: info
      })

    {:ok, state} = LiveSocket.init(state)
    state
  end

  # Passes on what arrives within this time, as the transport does.
  defp ended?(state, within) do
    receive do
      message ->
        case LiveSocket.handle_info(message, state) do
          {:ok, state} -> ended?(state, within)
          {:stop, {:shutdown, :restart}, _state} -> true
        end
    after
      within -> false
    end
  end

  # How long a connection lasts in all
  defp limit(ms) do
    put_setting(:sign_in_check_minutes, ms / 60_000)
    put_setting(:sign_in_check_grace_ms, 0)
  end

  defp ask(conn, email, page \\ @page),
    do: conn |> signed_in(email) |> get("/signed-in", page: page)

  test "S91 the sign-in ends: the page asks after the minutes that are set, not sooner", ctx do
    for minutes <- [1, 15, 1440] do
      put_setting(:sign_in_check_minutes, minutes)
      html = ctx.conn |> signed_in() |> get("/") |> html_response(200) |> LazyHTML.from_document()
      check = html |> LazyHTML.query("meta[name=sign-in-check]") |> LazyHTML.attribute("content")

      assert check == ["#{minutes * 60_000}"]
      # The connection waits for the answer.
      assert LiveSocket.limit_ms() == (minutes + 2) * 60_000
    end
  end

  test "S91 the sign-in ends: a connection through the proxy ends at the limit" do
    limit(100)
    assert "sam@example.com" |> open() |> ended?(1000)
    # Without an email nobody can use it, and it ends all the same.
    assert nil |> open() |> ended?(1000)
  end

  test "S91 the sign-in ends: a request that got through the proxy gives a new limit", ctx do
    limit(60_000)
    state = open("sam@example.com")
    limit(100)
    assert ctx.conn |> ask("Sam@example.com") |> response(204)
    assert ended?(state, 1000)

    # The old limit no longer counts.
    limit(300)
    state = open("sam@example.com")
    limit(60_000)
    assert ctx.conn |> ask("sam@example.com") |> response(204)
    refute ended?(state, 600)
  end

  test "S91 the sign-in ends: nobody else's request does, nor one of another page", ctx do
    limit(300)
    state = open("sam@example.com")
    limit(60_000)
    ask(ctx.conn, "priya@example.com")
    ask(ctx.conn, "sam@example.com", "fedcba9876543210")
    assert get(ctx.conn, "/signed-in", page: @page).status == 401
    assert ended?(state, 1000)
  end

  test "S91 the sign-in ends: what the browser sends over the connection doesn't help" do
    limit(200)
    state = open("sam@example.com")

    {:reply, _, _, state} =
      LiveSocket.handle_in({~s(["1","1","phoenix","heartbeat",{}]), opcode: :text}, state)

    assert ended?(state, 1000)
  end

  test "S91 the sign-in ends: a page without a usable name still has the limit" do
    limit(100)
    for page <- [nil, "", %{"a" => "b"}], do: assert(ended?(open("a@example.com", page), 1000))
  end

  test "S91 the sign-in ends: an admin's direct connection has no limit", %{conn: conn} do
    put_setting(:api_local_addr_ranges, ["192.0.2.0/24"])
    limit(50)
    refute nil |> open(@page, {192, 0, 2, 7}) |> ended?(300)

    direct = put_req_header(%{conn | host: "192.0.2.1"}, "accept", "text/html")
    direct = Plug.Test.put_peer_data(direct, %{address: {192, 0, 2, 7}, port: 1, ssl_cert: nil})
    refute direct |> get("/") |> html_response(200) =~ "sign-in-check"
    assert conn |> signed_in() |> get("/") |> html_response(200) =~ "sign-in-check"
  end
end
