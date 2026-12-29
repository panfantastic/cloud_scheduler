defmodule CloudScheduler.Scheduling.Warnings do
  @moduledoc """
  Tells people that an instance is about to stop: always its Slack channel, and in a direct
  message whoever has locked it, each at their own time. SPEC.md, section 6.

  One that didn't arrive is tried again at the next tick, until the stop.
  """

  require Logger

  alias CloudScheduler.Accounts.{DirectAdmin, User}
  alias CloudScheduler.{Inventory, Repo, Scheduling, Settings}
  alias CloudScheduler.Notifier.Message
  alias CloudScheduler.Scheduling.StopAlert

  def run(now, scope \\ :all) do
    if Settings.slack_bot_token() do
      longest = Enum.max([Settings.warn_minutes() | User.warn_choices()])

      now
      |> Scheduling.list_runs_to_warn!(
        DateTime.shift(now, minute: longest),
        [load: [instance: [:account, :locked_by]]] ++ Inventory.only(scope)
      )
      |> Enum.flat_map(&due(&1, now))
      |> send_all(now)
    end
  end

  # Who is to be told now: the channel, and whoever holds the lock.
  defp due(%{instance: %{locked_by: holder}} = run, now) do
    channel? = run.warned_at == nil and near?(run, now, Settings.warn_minutes())

    # Someone who connects straight from an admin network can't be found on Slack.
    holder? =
      holder != nil and run.told_holder_id != holder.id and not DirectAdmin.email?(holder.email) and
        near?(run, now, User.warn_minutes(holder))

    if(channel?, do: [{run, :channel}], else: []) ++ if holder?, do: [{run, :holder}], else: []
  end

  defp near?(run, now, minutes),
    do: not DateTime.after?(run.stop_at, DateTime.shift(now, minute: minutes))

  defp send_all([], _now), do: :ok

  # Side by side and with a limit on them all, so that the next tick is never late.
  defp send_all(alerts, now) do
    results =
      alerts
      |> Enum.map(
        &Task.Supervisor.async_nolink(CloudScheduler.TaskSupervisor, fn -> send_one(&1, now) end)
      )
      |> Task.yield_many(timeout: Settings.warn_limit_ms(), on_timeout: :kill_task)

    for {{run, _whom} = alert, {_task, result}} <- Enum.zip(alerts, results) do
      case result do
        {:ok, :ok} -> arrived(alert, now)
        {:ok, {:error, error}} -> failed(alert, error)
        {:exit, _logged} -> failed(alert, "The app had a problem")
        nil -> too_slow(run, alert)
      end
    end

    Inventory.broadcast_change()
  end

  defp arrived({run, :channel}, now), do: record(run, %{warned_at: now, warn_error: nil})

  defp arrived({run, :holder}, _now),
    do: record_holder(run, %{told_holder_id: run.instance.locked_by_id, dm_error: nil})

  defp failed({run, :channel}, error), do: record(run, %{warn_error: error})
  defp failed({run, :holder}, error), do: record_holder(run, %{dm_error: error})

  defp too_slow(run, alert) do
    error = "Slack didn't answer in time"
    Logger.warning("Can't warn about #{run.instance.external_id}: #{error}")
    failed(alert, error)
  end

  # Someone else can have locked it meanwhile, and then this says nothing about them.
  defp record_holder(%{instance: %{locked_by_id: holder_id}} = run, attrs) do
    Repo.transact(fn ->
      if Inventory.get_instance!(run.instance_id).locked_by_id == holder_id,
        do: record(run, attrs),
        else: {:ok, run}
    end)
  end

  # Fails as stale when the stop was moved meanwhile, and then this alert is about a stop
  # that no longer counts.
  defp record(run, attrs), do: Scheduling.record_warning(run, run.stop_at, attrs)

  defp send_one({run, whom}, now) do
    message = StopAlert.message(run, whom, now)
    targets = targets(run.instance, whom)

    if Settings.power_actions_live?() do
      first_that_works(targets, message)
    else
      Logger.info("Dry run: would warn #{inspect(targets)}: #{Message.to_text(message)}")
      :ok
    end
  end

  defp targets(instance, :holder), do: [{:user, instance.locked_by.email}]

  defp targets(%{account: account, tags: tags}, :channel) do
    [tags[account.slack_tag_key], account.default_slack_channel]
    |> Enum.map(&String.trim(&1 || ""))
    |> Enum.reject(&(&1 == ""))
    |> Enum.uniq()
    |> Enum.map(&{:channel, &1})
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
end
