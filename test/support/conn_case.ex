defmodule CloudSchedulerWeb.ConnCase do
  @moduledoc """
  For tests that send requests through the whole endpoint, sign-in included.
  `conn` has no email header. Add one with `signed_in/2`.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      @endpoint CloudSchedulerWeb.Endpoint

      use CloudSchedulerWeb, :verified_routes

      import Plug.Conn
      import Phoenix.ConnTest
      import CloudSchedulerWeb.ConnCase
      import CloudScheduler.Factory
    end
  end

  setup do
    CloudScheduler.DataCase.set_up()
    {:ok, conn: Phoenix.ConnTest.build_conn()}
  end

  @doc "Sends the header that oauth2-proxy would."
  def signed_in(conn, email \\ "sam@example.com") do
    Plug.Conn.put_req_header(conn, "x-forwarded-email", email)
  end
end
