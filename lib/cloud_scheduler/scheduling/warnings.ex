defmodule CloudScheduler.Scheduling.Warnings do
  @moduledoc """
  Tells someone that an instance is about to stop. SPEC.md, section 6.

  A warning that reached nobody is tried again at the next tick, until the stop.
  """

  require Logger

  alias CloudScheduler.Accounts.DirectAdmin
  alias CloudScheduler.{Inventory, Scheduling, Settings}

  def run(now, scope \\ :all) do
    if Settings.slack_bot_token() do
      now
      |> Scheduling.list_runs_to_warn!(
        DateTime.shift(now, minute: Settings.warn_minutes()),
        [load: [:last_touched_by, :power_actions, instance: [:account, :locked_by]]] ++
          Inventory.only(scope)
      )
      |> Enum.filter(&set_in_time?/1)
      |> warn_all(now)
    end
  end

  # Whoever sets a stop that near knows about it already, but not someone else who has
  # locked the instance.
  defp set_in_time?(%{instance: %{locked_by_id: holder}, last_touched_by_id: setter})
       when holder != nil and holder != setter,
       do: true

  defp set_in_time?(run) do
    set_at =
      run.power_actions
      |> Enum.filter(&(&1.action == :adjust))
      |> List.last()
      |> case do
        nil -> run.started_at
        adjustment -> adjustment.requested_at
      end

    DateTime.diff(run.stop_at, set_at) >= Settings.warn_minutes() * 60
  end

  defp warn_all([], _now), do: :ok

  # Side by side and with a limit on them all, so that the next tick is never late.
  defp warn_all(runs, now) do
    results =
      runs
      |> Enum.map(
        &Task.Supervisor.async_nolink(CloudScheduler.TaskSupervisor, fn -> warn(&1, now) end)
      )
      |> Task.yield_many(timeout: Settings.warn_limit_ms(), on_timeout: :kill_task)

    for {run, {_task, result}} <- Enum.zip(runs, results) do
      case result do
        {:ok, :ok} -> record(run, %{warned_at: now, warn_error: nil})
        {:ok, {:error, error}} -> record(run, %{warn_error: error})
        {:exit, _logged} -> record(run, %{warn_error: "The app had a problem"})
        nil -> too_slow(run)
      end
    end

    Inventory.broadcast_change()
  end

  defp too_slow(run) do
    error = "Slack didn't answer in time"
    Logger.warning("Can't warn about #{run.instance.external_id}: #{error}")
    record(run, %{warn_error: error})
  end

  # Fails as stale when the stop was moved meanwhile, and then this warning is about
  # a stop that no longer counts.
  defp record(run, attrs), do: Scheduling.record_warning(run, run.stop_at, attrs)

  defp warn(run, now) do
    message = message(run, now)

    cond do
      Settings.power_actions_live?() ->
        run |> targets() |> first_that_works(message)

      true ->
        Logger.info("Dry run: would warn #{inspect(targets(run))}: #{message}")
        :ok
    end
  end

  # Whoever locked it is the first to know.
  defp targets(%{instance: %{account: account, tags: tags}} = run) do
    people =
      [run.instance.locked_by, run.last_touched_by]
      |> Enum.reject(&(&1 == nil or DirectAdmin.email?(&1.email)))
      |> Enum.map(&{:user, &1.email})

    channels =
      [tags[account.slack_tag_key], account.default_slack_channel]
      |> Enum.map(&String.trim(&1 || ""))
      |> Enum.reject(&(&1 == ""))
      |> Enum.uniq()
      |> Enum.map(&{:channel, &1})

    Enum.uniq(people) ++ channels
  end

  defp first_that_works([], _message),
    do: {:error, "There is no Slack channel for this instance"}

  defp first_that_works(targets, message) do
    notifier = Application.fetch_env!(:cloud_scheduler, :notifier)

    Enum.reduce_while(targets, nil, fn {_kind, name} = target, _error ->
      case notifier.notify(target, message) do
        :ok ->
          {:halt, :ok}

        {:error, error} ->
          Logger.warning("Can't warn #{name} on Slack: #{error}")
          {:cont, {:error, error}}
      end
    end)
  end

  defp message(%{instance: instance} = run, now) do
    zone = run.timezone || Settings.default_timezone()
    stop = DateTime.shift_zone!(run.stop_at, zone)
    minutes = max(1, ceil(DateTime.diff(run.stop_at, now) / 60))
    unit = if minutes == 1, do: "minute", else: "minutes"

    "#{instance.name || instance.external_id} will stop in #{minutes} #{unit}, at " <>
      "#{Calendar.strftime(stop, "%H:%M")} (#{zone}). To keep it on longer, open it here: " <>
      "#{CloudSchedulerWeb.Endpoint.url()}/instances/#{instance.id}"
  end
end
