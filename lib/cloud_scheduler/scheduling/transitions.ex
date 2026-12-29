defmodule CloudScheduler.Scheduling.Transitions do
  @moduledoc """
  The ways a run changes, with the records that go with each. Every function here
  is called inside a transaction, and none of them calls the cloud.
  """

  alias CloudScheduler.{Accounts, Clock, Inventory, Operations, Scheduling, Settings}
  alias CloudScheduler.Accounts.User
  alias CloudScheduler.Scheduling.Lock

  @typedoc "When a run stops."
  @type stop :: {:at, DateTime.t()} | :indefinite

  @doc "The stop that a run gets when nobody chooses one."
  def default_stop(from), do: {:at, DateTime.shift(from, minute: Settings.default_run_minutes())}

  def stop_of(%{stop_mode: :indefinite}), do: :indefinite
  def stop_of(%{stop_mode: :at, stop_at: at}), do: {:at, at}

  @doc """
  The later of a run's stop and another. Indefinite is later than any time. A run
  whose stop failed was meant to be over, so its own stop no longer counts.
  """
  def at_least(%{status: :stop_failed}, stop), do: stop
  def at_least(%{stop_mode: :indefinite}, _stop), do: :indefinite
  def at_least(%{stop_at: stop_at}, {:at, at}), do: {:at, Enum.max([stop_at, at], DateTime)}

  @doc "Gives a start that hasn't worked yet its full time again."
  def start_afresh(run, now) do
    for %{action: :start, attempts: attempts} = start when attempts > 0 <- open_actions(run) do
      Operations.update_action!(start, %{timed_from: now, next_attempt_at: now})
    end
  end

  @doc "A run for an instance that was started outside the app."
  def adopt(instance, since) do
    open(instance, %{origin: :external, status: :running, started_at: since}, default_stop(since))
  end

  @doc "A run that starts the instance."
  def request_start(instance, now, stop, user) do
    attrs = %{origin: :one_off, started_at: now, last_touched_by_id: id(user)}
    request_start(instance, attrs, now, stop, user)
  end

  @doc "The same for a schedule, whose run counts from when it was due."
  def scheduled_start(instance, schedule, due_at, now, stop) do
    attrs = %{
      origin: :cron,
      started_at: due_at,
      schedule_id: schedule.id,
      timezone: schedule.timezone
    }

    request_start(instance, attrs, now, stop, nil)
  end

  defp request_start(instance, attrs, now, stop, user) do
    attrs =
      Map.merge(attrs, %{status: :starting, told_holder_id: told(instance, stop, now, user)})

    run = open(instance, attrs, stop)
    request(run, :start, now, user)
    run
  end

  defp open(instance, attrs, stop) do
    clear_error(instance)

    %{instance_id: instance.id}
    |> Map.merge(attrs)
    |> Map.merge(stop_attrs(stop))
    |> Scheduling.create_run!()
  end

  @doc "Moves the stop. A run whose stop had failed carries on."
  def adjust(run, instance, stop, now, user) do
    if stop != stop_of(run) do
      %{stop_at: new_stop_at, stop_mode: new_stop_mode} = stop_attrs(stop)

      Operations.create_action!(%{
        run_id: run.id,
        action: :adjust,
        status: :done,
        source: source(user),
        requested_by_id: id(user),
        requested_at: now,
        timed_from: now,
        old_stop_at: run.stop_at,
        new_stop_at: new_stop_at,
        new_stop_mode: new_stop_mode
      })
    end

    if run.status == :stop_failed, do: clear_error(instance)

    telling =
      if stop == stop_of(run),
        do: %{},
        else: %{
          warned_at: nil,
          warn_error: nil,
          told_holder_id: told(instance, stop, now, user),
          dm_error: nil
        }

    attrs = %{
      status: if(run.status == :stop_failed, do: :running, else: run.status),
      last_touched_by_id: id(user) || run.last_touched_by_id
    }

    Scheduling.update_run!(run, attrs |> Map.merge(stop_attrs(stop)) |> Map.merge(telling))
  end

  @doc "The holder of a lock is about to be `user`, who sees the stop as it is now."
  def locked(run, now, user) do
    told = if near?(stop_of(run), now, user), do: user.id
    Scheduling.update_run!(run, %{told_holder_id: told, dm_error: nil})
  end

  # Whoever holds the lock and sets a stop that near knows about it already.
  defp told(%{locked_by_id: id}, stop, now, %{id: id} = user),
    do: if(near?(stop, now, user), do: id)

  defp told(_instance, _stop, _now, _user), do: nil

  defp near?(:indefinite, _now, _user), do: false

  # Read afresh, because a page can have been open since before they chose another time.
  defp near?({:at, at}, now, user) do
    minutes = user.email |> Accounts.get_user!() |> User.warn_minutes()
    DateTime.diff(at, now) < minutes * 60
  end

  @doc "Asks for a stop. The caller has made the run `stopping`, or this does."
  def request_stop(run, instance, now, user) do
    # A start that is still on its way isn't sent again.
    for %{action: :start} = start <- open_actions(run) do
      Operations.update_action!(start, %{next_attempt_at: nil})
    end

    clear_error(instance)
    request(run, :stop, now, user)
    if run.status == :stopping, do: run, else: Scheduling.update_run!(run, %{status: :stopping})
  end

  @doc "Ends a run that was asked to stop before its start was ever sent."
  def cancel(run, instance, now, user) do
    close(open_actions(run), :failed, "It was stopped before the start was sent.")
    request(run, :stop, now, user)
    finish(run, instance, :user_stop, now)
  end

  @doc "The start is confirmed. Does nothing if it was before."
  def started(run, instance) do
    close(for(%{action: :start} = start <- open_actions(run), do: start), :done, nil)

    if run.status == :starting do
      clear_error(instance)
      Scheduling.update_run!(run, %{status: :running})
    end
  end

  @doc "Ends a run, and closes whatever was still waiting to be sent for it."
  def finish(run, instance, reason, at) when reason in [:user_stop, :scheduled_stop] do
    stop = last_stop(run)
    close([stop], :done, nil)
    close(open_actions(run) -- [stop], :failed, "It was stopped before the start was confirmed.")
    ended(run, instance, :ended, reason, at)
  end

  def finish(run, instance, :dry_run, at) do
    close(open_actions(run), :dry_run, nil)
    ended(run, instance, :ended, :dry_run, at)
  end

  def finish(run, instance, reason, at) do
    error =
      case reason do
        :gone -> "The instance no longer exists."
        :account_off -> "The account was switched off or removed."
        :unmanaged -> "The instance was taken off the scheduler."
        :external_stop -> "The instance was stopped outside the app."
      end

    close(open_actions(run), :failed, error)
    ended(run, instance, :ended, reason, at)
  end

  @doc "Gives up on a start or stop, and shows why on the instance."
  def give_up(action, run, instance, error, now) do
    close([action], :failed, error)
    Inventory.set_power_error!(instance, error, now)

    case action.action do
      :start ->
        Lock.stopped(instance.id)
        attrs = %{status: :failed, end_reason: :start_failed, ended_at: now}
        Scheduling.update_run!(run, attrs)

      :stop ->
        # The instance is still on, so the run stays open.
        Scheduling.update_run!(run, %{status: :stop_failed})
    end
  end

  defp ended(run, instance, status, reason, at) do
    clear_error(instance)
    Lock.stopped(instance.id)
    ended_at = Enum.max([at, run.started_at], DateTime)
    Scheduling.update_run!(run, %{status: status, end_reason: reason, ended_at: ended_at})
  end

  @doc """
  Why a run that was asked to stop has ended. If its stop was never sent, someone
  else stopped the instance, unless it never came on.
  """
  def stop_reason(run) do
    stop = last_stop(run)
    never_on? = Enum.any?(actions(run), &(&1.action == :start and &1.status != :done))

    cond do
      stop.attempts == 0 and not never_on? -> :external_stop
      stop.source == :user -> :user_stop
      true -> :scheduled_stop
    end
  end

  defp last_stop(run), do: run |> actions() |> Enum.filter(&(&1.action == :stop)) |> List.last()

  @doc "The run's starts and stops that aren't finished."
  def open_actions(run), do: Enum.filter(actions(run), &(&1.status in [:pending, :sent]))

  # Always read afresh: they change during a transaction.
  defp actions(run), do: Ash.load!(run, :power_actions).power_actions

  defp close(actions, status, error) do
    for action <- actions do
      Operations.update_action!(action, %{status: status, error: error, next_attempt_at: nil})
    end
  end

  defp request(run, action, now, user) do
    Operations.create_action!(%{
      run_id: run.id,
      action: action,
      status: :pending,
      source: source(user),
      requested_by_id: id(user),
      requested_at: now,
      timed_from: now,
      next_attempt_at: now
    })
  end

  defp clear_error(%{power_error: nil}), do: :ok
  defp clear_error(instance), do: Inventory.set_power_error!(instance, nil, nil)

  defp stop_attrs(:indefinite), do: %{stop_mode: :indefinite, stop_at: nil}
  defp stop_attrs({:at, at}), do: %{stop_mode: :at, stop_at: at}

  defp source(nil), do: :cron
  defp source(_user), do: :user

  defp id(nil), do: nil
  defp id(user), do: user.id

  @doc "Whether the run's start could still take effect in the cloud."
  def start_unconfirmed?(run) do
    Enum.any?(open_actions(run), fn action ->
      action.action == :start and
        DateTime.diff(Clock.now(), action.timed_from) < Settings.action_give_up_minutes() * 60
    end)
  end
end
