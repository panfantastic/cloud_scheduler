defmodule CloudSchedulerWeb.TestUsers do
  @moduledoc """
  Lets someone on an admin network act as one of the people in `TEST_USERS`, so that a
  test copy can be tried as several people without a sign-in proxy. SPEC.md, section 7.

  The browser's signed session holds the choice. `CloudSchedulerWeb.SignIn` honours it only
  while the setting names that person, and only for a direct connection. Meanwhile
  `CloudSchedulerWeb.Gate` turns the sign-in proxy away, so nobody can really use such a copy.
  """
  use CloudSchedulerWeb, :controller

  alias CloudScheduler.Accounts.DirectAdmin
  alias CloudScheduler.Settings

  @key "test_user"

  @doc "The test user that this session has chosen, or nil."
  def chosen(session) do
    email = session[@key]
    if email in Settings.test_users(), do: email
  end

  def switch(conn, params) do
    users = Settings.test_users()

    case params["email"] do
      "" when users != [] -> conn |> delete_session(@key) |> redirect(to: ~p"/")
      email when is_binary(email) -> act_as(conn, email, email in users)
      _ -> act_as(conn, nil, false)
    end
  end

  defp act_as(conn, email, true), do: conn |> put_session(@key, email) |> redirect(to: ~p"/")

  defp act_as(conn, _email, false) do
    conn |> put_status(404) |> text("This isn't one of the test users in TEST_USERS.")
  end

  @doc "Whether this person came straight from an admin network and acts as nobody else."
  def yourself?(user), do: DirectAdmin.email?(user.email)
end
