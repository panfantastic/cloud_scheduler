defmodule CloudScheduler.Scheduling.Warnings do
  @moduledoc """
  Tells people that an instance is about to stop: always its Slack channels, and in a
  direct message whoever has locked it, each at their own time. SPEC.md, section 6.

  One that didn't arrive is tried again at the next tick, until the stop.

  It also tells them that a stop is late, because the app was off or busy at its time.
  """

  require Logger

  alias CloudScheduler.Accounts.{DirectAdmin, User}
  alias CloudScheduler.{AlertChannels, Inventory, Repo, Scheduling, Settings}
  alias CloudScheduler.{Metrics, Notifier}
  alias CloudScheduler.Notifier.Message
  alias CloudScheduler.Scheduling.StopAlert

  # Minutes. After that, news of a late stop is of no use.
  @late_for 60

  def run(now, scope \\ :all) do
    if Settings.slack_bot_token() do
      longest = Enum.max([Settings.warn_minutes() | User.warn_choices()])

      now
      |> Scheduling.list_runs_to_warn!(
        DateTime.shift(now, minute: longest),
        [load: [instance: [:account, :locked_by]]] ++ Inventory.only(scope)
      )
      |> Enum.flat_map(&due(&1, now))
      |> Enum.concat(late(now, scope))
      |> send_all(now)
    end
  end

  defp late(now, scope) do
    load = [:late_holder, :power_actions, instance: [:account, :locked_by, :open_run]]

    now
    |> DateTime.shift(minute: -@late_for)
    |> Scheduling.list_late_runs!([load: load] ++ Inventory.only(scope))
    |> Enum.filter(&stopped_by_app?/1)
    |> Enum.flat_map(fn %{late_holder: holder} = run ->
      channel? = run.warned_at == nil
      holder? = tell?(run, holder)
      if(channel?, do: channels(run), else: []) ++ if holder?, do: [{run, :holder}], else: []
    end)
  end

  # Someone can have stopped it while the app was off, and then no stop is ever sent. Nor
  # is it news once the instance is on again.
  defp stopped_by_app?(%{status: :ended} = run),
    do: run.end_reason in [:scheduled_stop, :dry_run] and run.instance.open_run == nil

  # Until AWS has accepted it, it isn't stopping.
  defp stopped_by_app?(run),
    do: Enum.any?(run.power_actions, &(&1.action == :stop and &1.status == :sent))

  # Who is to be told now: the channels, and whoever holds the lock.
  defp due(%{instance: %{locked_by: holder}} = run, now) do
    channel? = run.warned_at == nil and near?(run, now, Settings.warn_minutes())

    holder? = tell?(run, holder) and near?(run, now, holder_minutes(run, holder))

    if(channel?, do: channels(run), else: []) ++ if holder?, do: [{run, :holder}], else: []
  end

  # An alert for each message that is still to be sent, with the channels to try for it.
  defp channels(%{instance: %{account: account, tags: tags}} = run) do
    groups = AlertChannels.groups(account, tags, Settings.default_slack_channel())
    left = Enum.reject(groups, fn names -> Enum.any?(names, &(&1 in run.told_channels)) end)

    cond do
      groups == [] and run.told_channels == [] -> [{run, {:channel, []}}]
      # What failed has been taken away meanwhile.
      left == [] -> [{run, :all_told}]
      true -> for names <- left, do: {run, {:channel, names}}
    end
  end

  # Someone who connects straight from an admin network can't be found on Slack.
  defp tell?(_run, nil), do: false

  defp tell?(run, holder),
    do: run.told_holder_id != holder.id and not DirectAdmin.email?(holder.email)

  # Their own time had passed when they set the stop, so theirs comes with the channel's.
  defp holder_minutes(%{knew_holder_id: id}, %{id: id} = holder),
    do: min(User.warn_minutes(holder), Settings.warn_minutes())

  defp holder_minutes(_run, holder), do: User.warn_minutes(holder)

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

    {holders, channels} =
      alerts
      |> Enum.zip_with(results, fn {run, whom} = alert, {_task, result} ->
        {run, whom, outcome(alert, result)}
      end)
      |> Enum.split_with(fn {_run, whom, _outcome} -> whom == :holder end)

    for {run, :holder, outcome} <- holders, do: record_holder_outcome(run, outcome)

    for {_id, [{run, _whom, _outcome} | _] = outcomes} <-
          Enum.group_by(channels, fn {run, _whom, _outcome} -> run.id end),
        do: record_channels(run, outcomes, now)

    Inventory.broadcast_change()
  end

  defp outcome(_alert, {:ok, outcome}), do: outcome

  defp outcome({_run, whom}, {:exit, _logged}),
    do: {:error, [{"The app had a problem", names(whom)}]}

  defp outcome({run, whom}, nil) do
    # It was cut off before it could be counted.
    to = if whom == :holder, do: :user, else: :channel
    Metrics.count(:slack_messages_total, [to, :failed])
    error = "Slack didn't answer in time"
    Logger.warning("Can't warn about #{run.instance.external_id}: #{error}")
    {:error, [{error, names(whom)}]}
  end

  # It isn't known which of them it was.
  defp names({:channel, names}), do: Enum.join(names, " or ")
  defp names(_whom), do: nil

  # Together, so that one that arrived is remembered when another has to be tried again.
  defp record_channels(run, outcomes, now) do
    told = for {_run, _whom, {:ok, name}} when name != nil <- outcomes, do: name
    failed = Enum.flat_map(outcomes, fn {_run, _whom, outcome} -> failures(outcome) end)
    attrs = %{told_channels: run.told_channels ++ told}

    if failed == [],
      do: record(run, Map.merge(attrs, %{warned_at: now, warn_error: nil})),
      else: record(run, Map.put(attrs, :warn_error, reasons(failed)))
  end

  defp failures({:error, failures}), do: failures
  defp failures({:ok, _name}), do: []

  # "Slack: channel_not_found (ops)". Two with the same reason are named together.
  defp reasons(failed) do
    failed
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map_join(", and ", fn
      {error, [nil]} -> error
      {error, names} -> "#{error} (#{Enum.join(names, ", ")})"
    end)
  end

  defp record_holder_outcome(run, {:ok, _name}) do
    attrs = %{told_holder_id: holder(run).id, knew_holder_id: nil, dm_error: nil}
    record_holder(run, attrs)
  end

  defp record_holder_outcome(run, {:error, [{error, _name}]}),
    do: record_holder(run, %{dm_error: error})

  defp holder(%{late_stop_at: nil} = run), do: run.instance.locked_by
  defp holder(run), do: run.late_holder

  defp record_holder(%{late_stop_at: at} = run, attrs) when at != nil, do: record(run, attrs)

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

  # Returns whom it reached, or each error and whom that was for.
  defp send_one({_run, :all_told}, _now), do: {:ok, nil}

  defp send_one({run, whom}, now) do
    message = StopAlert.message(run, if(whom == :holder, do: :holder, else: :channel), now)
    targets = targets(run, whom)

    if Settings.power_actions_live?() do
      first_that_works(targets, message)
    else
      Logger.info("Dry run: would warn #{inspect(targets)}: #{Message.to_text(message)}")
      {:ok, targets |> List.first({nil, nil}) |> elem(1)}
    end
  end

  defp targets(run, :holder), do: [{:user, holder(run).email}]

  defp targets(_run, {:channel, names}), do: for(name <- names, do: {:channel, name})

  defp first_that_works([], _message),
    do: {:error, [{"There is no Slack channel for this instance", nil}]}

  defp first_that_works(targets, message) do
    Enum.reduce_while(targets, {:error, []}, fn {_kind, name} = target, {:error, failures} ->
      case Notifier.send_message(target, message) do
        :ok ->
          {:halt, {:ok, name}}

        {:error, error} ->
          Logger.warning("Can't warn #{name} on Slack: #{error}")
          {:cont, {:error, failures ++ [{error, name}]}}
      end
    end)
  end
end
