defmodule CloudScheduler.Scheduling.Warnings do
  @moduledoc """
  Tells people that an instance is about to stop: always its Slack channels, and in a
  direct message whoever has locked it, each at their own time. SPEC.md, section 6.

  One that didn't arrive is tried again at the next tick, until the stop.

  It also tells them that a stop is late, because the app was off or busy at its time. And
  whoever holds the lock is told after the stop, if that wasn't possible before.
  """

  alias CloudScheduler.Accounts.{DirectAdmin, User}
  alias CloudScheduler.{AlertChannels, Inventory, Scheduling, Settings}
  alias CloudScheduler.Inventory.Rules
  alias CloudScheduler.Scheduling.{AlertDelivery, Transitions}

  # Minutes. After that, news of a late stop is of no use.
  @late_for 60

  @doc "Tells everyone who is due to be told, and waits until that is done."
  def run(now, scope \\ :all) do
    monitors = for pid <- start(now, scope), do: Process.monitor(pid)
    for ref <- monitors, do: receive(do: ({:DOWN, ^ref, _, _, _} -> :ok))
    :ok
  end

  @doc "Like `run/2`, without waiting for Slack, so that the next one is never late."
  def start(now, scope \\ :all) do
    if Settings.slack_bot_token(),
      do: now |> due(Inventory.only(scope)) |> Enum.map(&key/1) |> AlertDelivery.start(),
      else: []
  end

  @doc "An alert for each message that is due, as the run and whom to tell."
  def due(now, only) do
    near =
      for run <- near(now, 0, only),
          {at, alerts, _error} <- waiting(run),
          not DateTime.after?(at, now),
          alert <- alerts,
          do: alert

    near ++ late(now, only)
  end

  @doc "What an alert is about. Those to the channels of one run go together."
  def key({run, :holder}), do: {run.id, run.stop_at, {:holder, holder(run).id}}
  def key({run, _channels}), do: {run.id, run.stop_at, :channels}

  def holder(%{late_stop_at: nil} = run), do: run.instance.locked_by
  def holder(run), do: run.late_holder

  def late_for, do: @late_for

  @doc """
  When `run/2` next has something to do, or nil. It only looks so far ahead that the run each
  minute finds the rest. What has failed waits for that, and what is under way isn't counted.
  """
  def next(now, scope \\ :all) do
    if Settings.slack_bot_token() do
      only = Inventory.only(scope)

      near =
        for run <- near(now, 1, only),
            {at, [alert | _], nil} <- waiting(run),
            not AlertDelivery.under_way?(key(alert)),
            do: at

      late =
        for {run, whom} = alert <- late(now, only),
            if(whom == :holder, do: run.dm_error, else: run.warn_error) == nil,
            not AlertDelivery.under_way?(key(alert)),
            do: now

      # Never at once, so that nothing can make this go round without a rest.
      (near ++ late)
      |> Enum.map(&Enum.max([&1, DateTime.add(now, 1)], DateTime))
      |> Enum.min(DateTime, fn -> nil end)
    end
  end

  # Those that someone may have to be told about by now, or within some minutes.
  defp near(now, minutes, only) do
    longest = Enum.max([Settings.warn_minutes() | User.warn_choices()]) + minutes
    load = [instance: [:account, :locked_by]]

    Scheduling.list_runs_to_warn!(
      now,
      DateTime.shift(now, minute: longest),
      [load: load] ++ only
    )
  end

  defp late(now, only) do
    load = [:late_holder, :power_actions, instance: [:account, :locked_by, :open_run]]

    now
    |> DateTime.shift(minute: -@late_for)
    |> Scheduling.list_late_runs!([load: load] ++ only)
    |> Enum.filter(&(stopped_by_app?(&1) and on?(&1)))
    |> Enum.flat_map(fn %{late_holder: holder} = run ->
      # The channels are only told about one that is late.
      channel? = tell_channels?(run) and Transitions.late?(run, run.late_stop_at)
      holder? = tell?(run, holder)
      if(channel?, do: channels(run), else: []) ++ if holder?, do: [{run, :holder}], else: []
    end)
  end

  # Someone can have stopped it while the app was off, and then no stop is ever sent. Nor
  # is it news once the instance is on again.
  defp on?(run), do: run.instance.account.status == :on

  defp stopped_by_app?(%{status: :ended} = run),
    do: run.end_reason in [:scheduled_stop, :dry_run] and run.instance.open_run == nil

  # Until AWS has accepted it, it isn't stopping.
  defp stopped_by_app?(run),
    do: Enum.any?(run.power_actions, &(&1.action == :stop and &1.status == :sent))

  # Who is still to be told: from when, the alerts, and why that failed, if it has.
  defp waiting(%{instance: %{locked_by: holder}} = run) do
    channels =
      if tell_channels?(run),
        do: [{before(run, Settings.warn_minutes()), channels(run), run.warn_error}],
        else: []

    if tell?(run, holder),
      do: [{before(run, User.warn_minutes(holder)), [{run, :holder}], run.dm_error} | channels],
      else: channels
  end

  defp before(run, minutes), do: DateTime.shift(run.stop_at, minute: -minutes)

  # An alert for each message that is still to be sent, with the channels to try for it.
  defp channels(%{instance: %{account: account, tags: tags}} = run) do
    default = Settings.default_slack_channel()
    groups = AlertChannels.groups(account, tags, default, Settings.channel_tag_key())
    left = Enum.reject(groups, fn names -> Enum.any?(names, &(&1 in run.told_channels)) end)

    cond do
      groups == [] and run.told_channels == [] -> [{run, {:channel, []}}]
      # What failed has been taken away meanwhile.
      left == [] -> [{run, :all_told}]
      true -> for names <- left, do: {run, {:channel, names}}
    end
  end

  defp tell_channels?(run), do: run.warned_at == nil and not Rules.silenced?(run.instance.tags)

  # Someone who connects straight from an admin network can't be found on Slack.
  defp tell?(_run, nil), do: false

  defp tell?(run, holder),
    do: run.told_holder_id != holder.id and not DirectAdmin.email?(holder.email)
end
