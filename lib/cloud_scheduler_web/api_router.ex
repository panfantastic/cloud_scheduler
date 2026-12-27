defmodule CloudSchedulerWeb.ApiRouter do
  @moduledoc "The JSON API, built from the Ash domains."

  use AshJsonApi.Router,
    domains: [CloudScheduler.Inventory, CloudScheduler.Scheduling],
    prefix: "/api"
end
