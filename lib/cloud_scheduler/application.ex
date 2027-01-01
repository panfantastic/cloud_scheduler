defmodule CloudScheduler.Application do
  @moduledoc false

  use Application

  @impl true
  def start(_type, _args) do
    CloudScheduler.Settings.validate!()
    CloudScheduler.Settings.warn()

    children = children(CloudScheduler.Settings.metrics())
    Supervisor.start_link(children, strategy: :one_for_one, name: CloudScheduler.Supervisor)
  end

  # The metrics' port is last, so that a mistake in it can't take the one that the pages need.
  @doc false
  def children(metrics) do
    [
      CloudSchedulerWeb.Telemetry,
      CloudScheduler.Repo,
      {Ecto.Migrator,
       repos: Application.fetch_env!(:cloud_scheduler, :ecto_repos), skip: skip_migrations?()},
      CloudScheduler.Configuration,
      {Phoenix.PubSub, name: CloudScheduler.PubSub},
      CloudSchedulerWeb.LiveSocket.registry(),
      CloudScheduler.Notifier.Turns,
      CloudScheduler.Scheduling.AlertDelivery.registry(),
      # Each queue holds a connection to its region open, and by default there are 50.
      {Finch, name: CloudScheduler.Finch, pools: %{default: [size: 200]}},
      # After what its tasks need, so that they can finish when the app stops.
      {Task.Supervisor, name: CloudScheduler.TaskSupervisor},
      CloudScheduler.AWS.Session,
      CloudScheduler.Inventory.Checks
    ] ++
      demo() ++
      if(metrics, do: [CloudScheduler.Metrics], else: []) ++
      background() ++
      [CloudSchedulerWeb.Endpoint] ++
      if(metrics, do: [{CloudSchedulerWeb.MetricsServer, metrics}], else: [])
  end

  @impl true
  def config_change(changed, _new, removed) do
    CloudSchedulerWeb.Endpoint.config_change(changed, removed)
    :ok
  end

  # Tests run ticks and read queues themselves.
  defp background do
    if Application.get_env(:cloud_scheduler, :ticker, true),
      do: [
        {CloudScheduler.Inventory.EventListeners, of: :central},
        CloudScheduler.AccountWorkers,
        {CloudScheduler.Ticker, id: :tidy, tick: &CloudScheduler.Tick.tidy/0}
      ],
      else: []
  end

  # Development's made-up cloud. The module doesn't exist in other environments.
  defp demo do
    if Application.get_env(:cloud_scheduler, :demo, false), do: [CloudScheduler.Demo], else: []
  end

  # A release migrates its own database. In development, use `mix ecto.migrate`.
  defp skip_migrations?, do: System.get_env("RELEASE_NAME") == nil
end
