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

      @moduletag :ui
    end
  end

  setup do
    CloudScheduler.Fakes.reset()
  end
end
