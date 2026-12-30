defmodule CloudScheduler.Operations.Delivery do
  @moduledoc """
  Sends starts and stops, and checks on the ones that haven't taken effect.

  Each try books the next one before calling the cloud, so a crash can't lose an
  action, and two processes can't send the same one at once. Tries are timed from
  the request: at once, then after 2, 6 and 14 minutes. After 15 minutes the app
  gives up. Time spent waiting before it could be sent at all doesn't count. The times come from the settings.
  """

  require Logger

  alias CloudScheduler.{Batch, Clock, Inventory, Metrics, Operations, Provider, Repo, Settings}
  alias CloudScheduler.Inventory.Observer
  alias CloudScheduler.Scheduling.Transitions

  # Ticks are a minute apart but never exactly.
  @slack 5

  @doc """
  Tries every action that is due, and reads the instances of those that AWS has accepted,
  to see whether they have settled. Accounts that are slow don't hold up the others.
  """
  def send_due(scope \\ :all) do
    Batch.each(Operations.list_open_actions!(Inventory.only(scope, [:run])), fn action ->
      cond do
        due?(action) -> try_action(action.id)
        action.status == :sent -> Observer.read(load(action.id).run.instance)
        true -> :ok
      end
    end)
  end

  @doc "Tries whatever is due for one instance."
  def send_due_for(instance_id) do
    send_all(
      for action <- Operations.list_open_actions!(),
          action.run.instance_id == instance_id and due?(action),
          do: action.id
    )
  end

  @doc "Tries whatever is due for one run, in the caller's process."
  def send_for(run) do
    for action <- Transitions.open_actions(run), due?(action), do: try_action(action.id)
    :ok
  end

  defp send_all(ids), do: Batch.each(ids, &try_action/1)

  defp try_action(id) do
    with {:ok, instance} <- claim(id),
         # Reading it first checks its tag again, and may show that all is done.
         read = Observer.read(instance),
         {:ok, {:send, action}} <- decide(id, read) do
      result = apply(Provider, action, [instance])
      record(id, result)
      # Now it is on its way, which the pages say.
      Inventory.broadcast_change()
      if result == :ok, do: Observer.read(instance)
    end

    :ok
  end

  defp claim(id) do
    Repo.transact(fn ->
      action = load(id)

      if open?(action) and due?(action) do
        Operations.update_action!(action, %{next_attempt_at: next_attempt_at(action)})
        {:ok, action.run.instance}
      else
        {:error, :not_due}
      end
    end)
  end

  defp decide(id, read) do
    Repo.transact(fn ->
      action = load(id)
      state = action.run.instance.observed_state

      cond do
        # Finished by what was just read, or a stop was asked for meanwhile.
        not open?(action) or action.next_attempt_at == nil ->
          {:ok, :nothing}

        give_up?(action) ->
          give_up(action, read)
          {:ok, :nothing}

        read != :ok ->
          Logger.warning("Can't read #{label(action.run.instance)}: #{elem(read, 1)}")
          Operations.update_action!(action, %{error: message(read)})
          {:ok, :nothing}

        {action.action, state} in [start: :stopped, stop: :running] ->
          {:ok, prepare(action)}

        {action.action, state} in [start: :stopping, stop: :pending, stop: :stopped] ->
          # It can't be sent yet, so look again at the next tick.
          now = Clock.now()
          timed_from = if action.attempts == 0, do: now, else: action.timed_from
          Operations.update_action!(action, %{next_attempt_at: now, timed_from: timed_from})
          {:ok, :nothing}

        true ->
          {:ok, :nothing}
      end
    end)
  end

  defp prepare(action) do
    if Settings.power_actions_live?() do
      Operations.update_action!(restart_timing(action), %{attempts: action.attempts + 1})
      {:send, action.action}
    else
      %{run: %{instance: instance} = run} = action
      Logger.info("Dry run: would have sent a #{action.action} to #{label(instance)}")
      Transitions.finish(run, instance, :dry_run, Clock.now())
      :nothing
    end
  end

  # One that had to wait is timed from its first try.
  defp restart_timing(%{attempts: 0, timed_from: from, requested_at: at} = action)
       when from != at do
    action = %{action | timed_from: Clock.now()}
    attrs = %{timed_from: action.timed_from, next_attempt_at: next_attempt_at(action)}
    Operations.update_action!(action, attrs)
  end

  defp restart_timing(action), do: action

  defp record(id, result) do
    with {:error, error} <- result, do: Logger.warning("Action #{id} was refused: #{error}")

    Repo.transact(fn ->
      action = load(id)
      # An event can have confirmed it already.
      if open?(action), do: Operations.update_action!(action, outcome(result))
      {:ok, action}
    end)
    |> note_delay(result)
  end

  # Only the first time that AWS accepts it. It is sent again if nothing happens.
  defp note_delay({:ok, %{status: status, attempts: attempts, run: run} = action}, :ok)
       when status == :pending or attempts == 1 do
    due =
      case action do
        %{source: :cron, action: :start} ->
          run.started_at

        # Someone can have taken the stop time away just now.
        %{source: :cron, action: :stop} when run.stop_at != nil ->
          Enum.max([run.stop_at, run.came_on_at || run.stop_at], DateTime)

        _asked_for ->
          action.requested_at
      end

    Metrics.took(:action_delay_seconds, action.action, DateTime.diff(Clock.now(), due))
  end

  defp note_delay(_action, _result), do: :ok

  defp outcome(:ok), do: %{status: :sent, error: nil}
  defp outcome(error), do: %{error: message(error)}

  defp give_up(%{run: %{instance: instance} = run} = action, read) do
    wanted = if action.action == :start, do: "running", else: "stopped"

    error =
      (read != :ok && message(read)) || action.error ||
        "AWS didn't report the instance as #{wanted} within " <>
          "#{Settings.action_give_up_minutes()} minutes."

    error = String.trim_trailing(error, ".") <> ". Try again, or contact support."
    Logger.warning("Gave up on a #{action.action} of #{label(instance)}: #{error}")
    Transitions.give_up(action, run, instance, error, Clock.now())
  end

  defp message({:error, :not_found}), do: "AWS can't find the instance."

  # Everyone sees these, and only some people may see how the accounts are set up.
  defp message({:error, error}) do
    error
    |> to_string()
    |> String.replace(~r/arn:aws[^\s,;"']*[^\s,;"':.]/, "(role hidden)")
    |> String.replace(~r/\b[0-9]{12}\b/, "(account hidden)")
  end

  defp label(%{name: name, external_id: id}) when name in [nil, id], do: id
  defp label(%{name: name, external_id: id}), do: "#{name} (#{id})"

  defp load(id), do: Operations.get_action!(id, load: [run: [instance: :account]])

  defp open?(action), do: action.status in [:pending, :sent]

  defp due?(%{next_attempt_at: nil}), do: false
  defp due?(%{next_attempt_at: at}), do: DateTime.diff(at, Clock.now()) <= @slack

  defp give_up?(action), do: elapsed(action) >= Settings.action_give_up_minutes() * 60 - @slack

  defp elapsed(action), do: DateTime.diff(Clock.now(), action.timed_from)

  # The waits double, so the tries are 1, 3, 7... first waits after the request.
  defp next_attempt_at(action) do
    first = Settings.action_first_wait_minutes() * 60
    passed = elapsed(action) + @slack
    next = first |> Stream.iterate(&(&1 * 2 + first)) |> Enum.find(&(&1 > passed))
    DateTime.add(action.timed_from, min(next, Settings.action_give_up_minutes() * 60))
  end
end
