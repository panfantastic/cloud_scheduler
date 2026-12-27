{:ok, _} = CloudScheduler.Fakes.start()

unless :ui in ExUnit.configuration()[:exclude] do
  {:ok, _} = PhoenixTest.Playwright.Supervisor.start_link()
  Application.put_env(:phoenix_test, :base_url, CloudSchedulerWeb.Endpoint.url())
end

ExUnit.start()
Ecto.Adapters.SQL.Sandbox.mode(CloudScheduler.Repo, :manual)
