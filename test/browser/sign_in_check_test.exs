defmodule CloudSchedulerWeb.Browser.SignInCheckTest do
  use CloudSchedulerWeb.BrowserCase

  @moduletag :capture_log

  # The page asks every second, and connections last 2 seconds.
  setup do
    put_setting(:sign_in_check_minutes, 1 / 60)
    put_setting(:sign_in_check_grace_ms, 1000)
    account()
    cloud_instance("i-1", state: :running)
    CloudScheduler.Inventory.Poller.poll_all()
    :ok
  end

  defp js(conn, script) do
    evaluate(conn, script, &send(self(), {:js, &1}))
    assert_received {:js, value}
    value
  end

  defp typing(conn) do
    conn
    |> visit("/me")
    |> assert_has("[data-phx-main].phx-connected")
    |> evaluate(~s|(() => {
         window.mark = "same page"
         window.ended = 0
         liveSocket.getSocket().onClose(() => window.ended++)
         const field = document.querySelector("#contact")
         field.focus()
         field.value = "half a na"
       })()|)
  end

  test "S91 the sign-in ends: while it is good, the page and what is typed stay", ctx do
    conn = typing(ctx.conn)
    Process.sleep(5000)

    assert js(conn, "[window.mark, window.ended, document.activeElement.id, contact.value]") ==
             ["same page", 0, "contact", "half a na"]
  end

  test "S91 the sign-in ends: then the page is gone, wherever it was", %{conn: conn} do
    conn = conn |> visit("/") |> assert_has("[data-phx-main].phx-connected")
    # From now on, no request has an email that the app believes.
    put_setting(:auth_email_header, "x-other")

    conn
    |> assert_has("body", text: "Not signed in", timeout: 5000)
    |> refute_has("body", text: "i-1")
    |> screenshot("s91_ended.png")
  end

  # Every request fails until `allow`, and is counted.
  @block "window.asked = 0; window.real = window.fetch; " <>
           "window.fetch = () => {window.asked++; return Promise.reject(new Error('off'))}; 1"
  @allow "window.fetch = window.real; 1"

  test "S91 the sign-in ends: asks again soon after a request that failed", %{conn: conn} do
    put_setting(:sign_in_check_minutes, 4 / 60)
    put_setting(:sign_in_check_grace_ms, 4000)
    conn = typing(conn)
    # The first request is after 4 seconds, and the connection ends after 8.
    js(conn, @block)
    Process.sleep(4500)
    assert js(conn, "window.asked") == 1
    js(conn, @allow)
    Process.sleep(2800)
    # Without the one after 5 seconds, a slow one after 8 would be too late.
    js(conn, @block)
    Process.sleep(2700)

    assert js(conn, "[window.mark, window.ended, contact.value]") == ["same page", 0, "half a na"]
  end

  test "S91 the sign-in ends: a page that can't ask is cut off, and connects again", ctx do
    conn = typing(ctx.conn)
    js(conn, @block)
    Process.sleep(4000)
    assert js(conn, "window.ended") > 0
    assert_has(conn, "[data-phx-main].phx-connected")
    assert js(conn, "[window.mark, contact.value]") == ["same page", "half a na"]
  end

  test "S91 the sign-in ends: the minutes count from the last request", %{conn: conn} do
    put_setting(:sign_in_check_minutes, 3 / 60)
    put_setting(:sign_in_check_grace_ms, 60_000)
    conn = typing(conn)

    js(
      conn,
      "window.asked = 0; window.real = window.fetch; " <>
        "window.fetch = (...all) => {window.asked++; return window.real(...all)}; 1"
    )

    Process.sleep(2000)
    js(conn, "liveSocket.getSocket().conn.close(); 1")
    Process.sleep(1800)
    assert js(conn, "window.asked") == 1
    Process.sleep(2000)
    assert js(conn, "window.asked") == 2
  end

  test "S91 the sign-in ends: asks when the connection ends, and when it is looked at", ctx do
    put_setting(:sign_in_check_minutes, 60)
    conn = typing(ctx.conn)
    js(conn, @block)
    js(conn, "document.dispatchEvent(new Event('visibilitychange')); 1")
    # It asked just now, when the page opened.
    assert js(conn, "window.asked") == 0
    later = "Date.now = (now => () => now() + 61 * 60000)(Date.now); "
    js(conn, later <> "document.dispatchEvent(new Event('visibilitychange')); 1")
    Process.sleep(200)
    assert js(conn, "window.asked") == 1

    js(conn, "liveSocket.getSocket().conn.close(); 1")
    Process.sleep(500)
    assert js(conn, "window.asked") == 2
  end
end
