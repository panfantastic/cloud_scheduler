defmodule CloudScheduler.Scheduling.Warnings do
  @moduledoc """
  Tells people that an instance is about to stop: always its Slack channels, and in a
  direct message whoever has locked it or is subscribed to it, each at their own time.
  SPEC.md, section 6.

  One that didn't arrive is tried again at the next tick, until the stop.

  It also tells them that a stop is late, because the app was off or busy at its time. And
  those who get a direct message are told after the stop, if that wasn't possible before.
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
  def key({run, {:person, _id} = person}), do: {run.id, run.stop_at, person}
  def key({run, _channels}), do: {run.id, run.stop_at, :channels}

  @people [:personal_alerts, instance: [:locked_by, subscriptions: :user]]

  @doc """
  Who gets a direct message about this stop, each once, and whether that is as the `:holder` of
  the lock or as a `:subscriber`.
  """
  def people(%{late_stop_at: nil} = run) do
    %{instance: %{locked_by: holder, subscriptions: subscriptions}} =
      Ash.load!(run, @people, lazy?: true)

    [{holder, :holder} | for(%{user: user} <- subscriptions, do: {user, :subscriber})]
    # Someone who connects straight from an admin network can't be found on Slack.
    |> Enum.reject(fn {user, _role} -> user == nil or DirectAdmin.email?(user.email) end)
    |> Enum.uniq_by(fn {user, _role} -> user.id end)
  end

  # Once the stop has begun, it is whoever was still to be told then.
  def people(run) do
    for %{late_as: role, user: user} when role != nil <-
          Ash.load!(run, [personal_alerts: :user], lazy?: true).personal_alerts,
        do: {user, role}
  end

  @doc "Those of them who haven't been told yet."
  def untold(run) do
    run = Ash.load!(run, :personal_alerts, lazy?: true)
    Enum.reject(people(run), fn {user, _role} -> match?(%{told_at: %{}}, alert(run, user.id)) end)
  end

  @doc "One of them, by ID, and their role. Nil if they no longer are."
  def person(run, id), do: Enum.find(people(run), fn {user, _role} -> user.id == id end)

  defp alert(run, id), do: Enum.find(run.personal_alerts, &(&1.user_id == id))

  defp error(run, {:person, id}), do: with(%{error: error} <- alert(run, id), do: error)
  defp error(run, _channels), do: run.warn_error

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
            error(run, whom) == nil,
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
    load = [:personal_alerts, instance: [:account, :locked_by, subscriptions: :user]]

    Scheduling.list_runs_to_warn!(
      now,
      DateTime.shift(now, minute: longest),
      [load: load] ++ only
    )
  end

  defp late(now, only) do
    load = [
      :power_actions,
      personal_alerts: :user,
      instance: [:account, :locked_by, :open_run]
    ]

    now
    |> DateTime.shift(minute: -@late_for)
    |> Scheduling.list_late_runs!([load: load] ++ only)
    |> Enum.filter(&(stopped_by_app?(&1) and on?(&1)))
    |> Enum.flat_map(fn run ->
      # The channels are only told about one that is late.
      channel? = tell_channels?(run) and Transitions.late?(run, run.late_stop_at)
      people = for {user, _role} <- untold(run), do: {run, {:person, user.id}}
      if(channel?, do: channels(run), else: []) ++ people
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
  defp waiting(run) do
    channels =
      if tell_channels?(run),
        do: [{before(run, Settings.warn_minutes()), channels(run), run.warn_error}],
        else: []

    people =
      for {user, _role} <- untold(run) do
        person = {:person, user.id}
        {before(run, User.warn_minutes(user)), [{run, person}], error(run, person)}
      end

    people ++ channels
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
end
