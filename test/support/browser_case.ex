defmodule CloudSchedulerWeb.BrowserCase do
  @moduledoc """
  For tests that drive a real browser, signed in as sam@example.com. End each
  with `screenshot/2`. The files go to `tmp/screenshots`.
  """

  use ExUnit.CaseTemplate

  using do
    quote do
      use PhoenixTest.Playwright.Case,
        async: false,
        browser_context_opts: [
          extra_http_headers: [%{name: "x-forwarded-email", value: "sam@example.com"}]
        ]

      use CloudSchedulerWeb, :verified_routes

      import CloudScheduler.Factory
      import CloudSchedulerWeb.BrowserCase, only: [choose_zone: 3]

      @moduletag :ui
    end
  end

  setup do
    CloudScheduler.Fakes.reset()
  end

  @doc "Finds a time zone by typing its whole name, and chooses it."
  def choose_zone(conn, box, zone) do
    alias PhoenixTest.Playwright

    conn
    |> Playwright.click(box)
    |> Playwright.type(box, zone)
    |> Playwright.click("#{box}-list [role=option][data-zone='#{zone}']")
    |> PhoenixTest.assert_has("#{box}[aria-expanded=false]")
    |> PhoenixTest.assert_has(box, value: zone)
  end
end
