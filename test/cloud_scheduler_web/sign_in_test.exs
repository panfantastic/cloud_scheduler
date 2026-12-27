defmodule CloudSchedulerWeb.SignInTest do
  use CloudSchedulerWeb.ConnCase

  import Phoenix.LiveViewTest

  alias CloudScheduler.Accounts

  test "S17 no email: every page and API route answers 401", %{conn: conn} do
    paths =
      for %{path: path} <- Phoenix.Router.routes(CloudSchedulerWeb.Router),
          do: String.replace(path, ~r/[:*]\w+/, "x")

    assert "/" in paths and "/api" in paths

    for path <- paths ++ ["/api/instances", "/no-such-page"],
        method <- [:get, :post, :patch, :delete] do
      conn = dispatch(conn, @endpoint, method, path)
      assert {method, path, conn.status} == {method, path, 401}
      assert conn.halted
    end

    assert Accounts.list_users!() == []
  end

  test "S17 no email: a header without one usable email answers 401", %{conn: conn} do
    for value <- ["", "   ", "not-an-email", "a@example.com,b@example.com"] do
      assert {value, conn |> signed_in(value) |> get("/") |> response(401)} |> elem(0) == value
    end

    twice = %{
      conn
      | req_headers: [
          {"x-forwarded-email", "a@example.com"},
          {"x-forwarded-email", "b@example.com"}
        ]
    }

    assert twice |> get("/") |> response(401)
    assert Accounts.list_users!() == []
  end

  test "S17 no email: the API explains the 401 as JSON", %{conn: conn} do
    body = conn |> get("/api/instances") |> json_response(401)
    assert [%{"status" => "401", "detail" => detail}] = body["errors"]
    assert detail =~ "x-forwarded-email"
  end

  test "S17 no email: a live connection is refused too", %{conn: conn} do
    # A page's signed session token must not be enough without the header.
    page = conn |> signed_in() |> get("/")
    stripped = %{page | req_headers: []}

    assert {:error, {:redirect, %{to: "/"}}} = live(stripped)
  end

  test "an email in the header signs the person in", %{conn: conn} do
    {:ok, view, html} = conn |> signed_in(" Sam@Example.com ") |> live("/")

    assert html =~ "sam@example.com"
    assert render(view) =~ "sam@example.com"
    assert [%{last_seen_at: seen} = user] = Accounts.list_users!()
    assert to_string(user.email) == "sam@example.com"
    assert seen == CloudScheduler.FakeClock.now()
  end

  test "coming back updates the same user", %{conn: conn} do
    conn |> signed_in() |> get("/")
    later = CloudScheduler.FakeClock.advance(hour: 1)
    conn |> signed_in("SAM@example.com") |> get("/")

    assert [%{last_seen_at: ^later}] = Accounts.list_users!()
  end

  test "a signed-in request reaches the API", %{conn: conn} do
    assert conn |> signed_in() |> get("/api/no-such-thing") |> json_response(404)
  end

  test "the header's name is configurable", %{conn: conn} do
    put_setting(:auth_email_header, "x-auth-request-email")

    assert conn |> signed_in() |> get("/") |> response(401)

    assert conn
           |> put_req_header("x-auth-request-email", "sam@example.com")
           |> get("/")
           |> html_response(200)
  end

  test "a development email stands in for the header, which still wins", %{conn: conn} do
    put_setting(:dev_user_email, "dev@localhost")

    assert conn |> get("/") |> html_response(200) =~ "dev@localhost"
    assert conn |> signed_in() |> get("/") |> html_response(200) =~ "sam@example.com"
  end
end
