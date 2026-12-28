defmodule CloudScheduler.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    CloudScheduler.Settings.validate!()

    children =
      [
        CloudSchedulerWeb.Telemetry,
        CloudScheduler.Repo,
        {Ecto.Migrator,
         repos: Application.fetch_env!(:cloud_scheduler, :ecto_repos), skip: skip_migrations?()},
        CloudScheduler.Configuration,
        {Phoenix.PubSub, name: CloudScheduler.PubSub},
        {Task.Supervisor, name: CloudScheduler.TaskSupervisor},
        {Finch, name: CloudScheduler.Finch},
        CloudScheduler.AWS.Session,
        CloudScheduler.Inventory.Checks
      ] ++
        demo() ++
        Enum.map(
          CloudScheduler.Settings.event_queue_urls(),
          &{CloudScheduler.Inventory.EventListener, &1}
        ) ++
        ticker() ++
        [CloudSchedulerWeb.Endpoint]

    Supervisor.start_link(children, strategy: :one_for_one, name: CloudScheduler.Supervisor)
  end

  @impl true
  def config_change(changed, _new, removed) do
    CloudSchedulerWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # Tests run ticks themselves.
  defp ticker do
    if Application.get_env(:cloud_scheduler, :ticker, true), do: [CloudScheduler.Ticker], else: []
  end

  # Development's made-up cloud. The module doesn't exist in other environments.
  defp demo do
    if Application.get_env(:cloud_scheduler, :demo, false), do: [CloudScheduler.Demo], else: []
  end

  # A release migrates its own database. In development, use `mix ecto.migrate`.
  defp skip_migrations?, do: System.get_env("RELEASE_NAME") == nil
end
