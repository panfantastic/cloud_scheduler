defmodule CloudScheduler.Scheduling.Commands do
  @moduledoc "What users can do to an instance's run, and the rules it shares with schedules."

  alias CloudScheduler.{Clock, Inventory, Repo, Scheduling, Settings}
  alias CloudScheduler.Inventory.Observer
  alias CloudScheduler.Operations.Delivery
  alias CloudScheduler.Scheduling.{Lock, Transitions}

  @not_running "This instance isn't running. Start it instead."
  @stop_sent "The stop has already been sent. If you still need the instance, start it again."

  def start(args, user) do
    # What the app last saw can be minutes old, and here it decides what happens.
    with {:ok, instance} <- Inventory.get_instance(args.instance_id, load: :account) do
      Observer.read(instance)
    end

    command(args, user, fn instance, run, now ->
      with {:ok, stop} <- chosen_stop(args, now), do: start(instance, run, stop, now, user)
    end)
  end

  defp start(instance, nil, stop, now, user) do
    stop = stop || Transitions.default_stop(now)
    {:ok, Transitions.request_start(instance, now, stop, user)}
  end

  # On its way off: the old run is over, and a new one waits its turn.
  defp start(instance, run, stop, now, user) do
    cond do
      on_its_way_off?(run, instance) ->
        Transitions.finish(run, instance, Transitions.stop_reason(run), now)
        start(instance, nil, stop, now, user)

      run.status == :stopping ->
        refuse(
          "A stop has been sent, but AWS hasn't started stopping the instance. " <>
            "Try again in a minute."
        )

      # Without a choice, a start never makes a run shorter.
      true ->
        stop = stop || Transitions.at_least(run, Transitions.default_stop(now))
        {:ok, Transitions.adjust(run, instance, stop, now, user)}
    end
  end

  @doc "Whether the stop that a run was asked for is happening."
  def on_its_way_off?(run, instance) do
    run.status in [:stopping, :stop_failed] and instance.observed_state in [:stopping, :stopped]
  end

  def set_stop_time(args, user) do
    command(args, user, fn instance, run, now ->
      with :ok <- can_adjust(run),
           {:ok, stop} when stop != nil <- chosen_stop(args, now) do
        {:ok, Transitions.adjust(run, instance, stop, now, user)}
      else
        {:ok, nil} -> refuse("Give a stop time, or indefinite.")
        refusal -> refusal
      end
    end)
  end

  def extend(%{minutes: 0}, _user), do: refuse("There is nothing to add or take off.")

  def extend(args, user) do
    command(args, user, fn instance, run, now ->
      with :ok <- can_adjust(run),
           {:at, stop_at} <- Transitions.stop_of(run) do
        # A stop that failed is in the past.
        from = Enum.max([stop_at, now], DateTime)

        with {:ok, stop} <- future(DateTime.shift(from, minute: args.minutes), now),
             do: {:ok, Transitions.adjust(run, instance, stop, now, user)}
      else
        :indefinite -> refuse("This run has no stop time to extend. Set one instead.")
        refusal -> refusal
      end
    end)
  end

  def follow_schedule(args, user) do
    command(args, user, fn instance, run, now ->
      schedules = Scheduling.list_schedules!(instance.id, load: :under_way_until)

      with :ok <- can_adjust(run),
           %DateTime{} = stop_at <- scheduled_end(schedules) do
        {:ok, Transitions.adjust(run, instance, {:at, stop_at}, now, user)}
      else
        nil -> refuse("No scheduled time is under way. Choose a stop time instead.")
        refusal -> refusal
      end
    end)
  end

  @doc "When the scheduled time under way ends, the latest if there are several, or nil."
  def scheduled_end(schedules) do
    schedules
    |> Enum.map(& &1.under_way_until)
    |> Enum.reject(&is_nil/1)
    |> Enum.max(DateTime, fn -> nil end)
  end

  def stop(args, user) do
    command(args, user, fn
      _instance, nil, _now ->
        refuse(@not_running)

      _instance, %{status: :stopping}, _now ->
        refuse(@stop_sent)

      instance, run, now ->
        if never_sent?(run),
          do: {:ok, Transitions.cancel(run, instance, now, user)},
          else: {:ok, Transitions.request_stop(run, instance, now, user)}
    end)
  end

  @doc "Locks an instance that is on, until it stops."
  def lock(args, user) do
    change_lock(args, fn instance, now ->
      with :ok <- can_control(instance) do
        run = open_run(instance, now)

        case Lock.verdict(Ash.load!(instance, :locked_by), user) do
          {:own, _user} ->
            {:ok, instance}

          {:admin, holder} ->
            refuse("#{holder.email} has locked this instance. Unlock it first, then lock it.")

          {:shut, _holder} ->
            Lock.check(instance, user, nil)

          :open when user == nil ->
            refuse("Only someone who is signed in can lock an instance.")

          :open when run == nil or run.status == :stopping ->
            refuse("It can only be locked while it is on.")

          :open ->
            # If someone else has been warned, this user hasn't.
            if run.last_touched_by_id != user.id,
              do: Scheduling.update_run!(run, %{warned_at: nil})

            Inventory.set_lock(instance, user.id, true)
        end
      end
    end)
  end

  def unlock(args, user) do
    change_lock(args, fn instance, _now ->
      with :ok <- Lock.check(instance, user, args[:override_lock]),
           do: {:ok, Lock.clear(instance)}
    end)
  end

  @doc "Whether the lock ends when the instance next stops."
  def set_unlock_on_stop(args, user) do
    change_lock(args, fn instance, _now ->
      with :ok <- Lock.check(instance, user, args[:override_lock]) do
        if instance.locked_by_id,
          do: Inventory.set_lock(instance, instance.locked_by_id, args.unlock_on_stop),
          else: refuse("Nobody has locked this instance, so there is no lock to change.")
      end
    end)
  end

  # Nothing is sent to AWS for a lock.
  defp change_lock(args, change) do
    result =
      Repo.transact(fn ->
        with {:ok, instance} <- Inventory.get_instance(args.instance_id),
             do: change.(instance, Clock.now())
      end)

    with {:ok, instance} <- result do
      Inventory.broadcast_change()
      Ash.load(instance, :locked_by_email)
    end
  end

  defp never_sent?(%{status: :starting} = run) do
    Enum.all?(Transitions.open_actions(run), &(&1.attempts == 0))
  end

  defp never_sent?(_run), do: false

  # Decides in one transaction, then sends whatever that calls for.
  defp command(args, user, decide) do
    with {:ok, run} <- decide(args, user, decide) do
      Delivery.send_for(run)
      changed(run)
    end
  end

  defp decide(args, user, decide) do
    Repo.transact(fn ->
      now = Clock.now()

      with {:ok, instance} <- Inventory.get_instance(args.instance_id),
           :ok <- can_control(instance),
           run = open_run(instance, now),
           :ok <- Lock.check(instance, user, args[:override_lock]) do
        decide.(instance, run, now)
      end
    end)
  end

  defp changed(run) do
    Inventory.broadcast_change()
    Scheduling.get_run(run.id, load: [:last_touched_by_email])
  end

  @doc "The open run. An instance can be on without one for a moment, such as after a dry run."
  def open_run(instance, now) do
    case Scheduling.get_open_run!(instance.id) do
      nil when instance.observed_state in [:pending, :running] -> Transitions.adopt(instance, now)
      run -> run
    end
  end

  @doc "`:ok`, or why the app may not touch an instance."
  def can_control(instance) do
    if Ash.load!(instance, :account, lazy?: true).account.status == :on,
      do: check_instance(instance),
      else:
        refuse(
          "This instance's account is switched off, so the scheduler does nothing there. " <>
            "Ask support to switch it on."
        )
  end

  defp check_instance(%{observed_state: state})
       when state in [:shutting_down, :terminated, :gone],
       do: refuse("This instance no longer exists in AWS. Choose another.")

  defp check_instance(%{managed: false}) do
    refuse(
      "This instance isn't managed by the scheduler: its " <>
        "#{Settings.managed_tag_key()} tag is missing or turned off. " <>
        "To manage it here, set that tag to #{hd(Settings.managed_tag_values())} in AWS."
    )
  end

  defp check_instance(%{controllable: false}),
    do:
      refuse(
        "The scheduler can't start or stop this instance, because it is a Spot instance, in an " <>
          "Auto Scaling group or without an EBS root disk. Manage it in AWS."
      )

  defp check_instance(_instance), do: :ok

  defp can_adjust(nil), do: refuse(@not_running)
  defp can_adjust(%{status: :stopping}), do: refuse(@stop_sent)
  defp can_adjust(_run), do: :ok

  # nil when the user didn't choose.
  defp chosen_stop(args, now) do
    case {args[:minutes], args[:stop_at], args[:stop_mode]} do
      {nil, nil, nil} -> {:ok, nil}
      {nil, nil, :indefinite} -> {:ok, :indefinite}
      {nil, nil, :at} -> refuse("Give a stop time, or indefinite.")
      {minutes, nil, mode} when mode != :indefinite -> {:ok, minutes_from(now, minutes)}
      {nil, stop_at, mode} when mode != :indefinite -> future(stop_at, now)
      _several -> refuse("Give a length, a stop time or indefinite, and not more than one.")
    end
  end

  defp minutes_from(now, minutes), do: {:at, DateTime.shift(now, minute: minutes)}

  # The limit keeps typing mistakes from breaking the calendar, which ends in 9999.
  defp future(stop_at, now) do
    cond do
      not DateTime.after?(stop_at, now) ->
        refuse("That stop time has already passed. Choose a later one.")

      DateTime.after?(stop_at, DateTime.shift(now, year: 100)) ->
        refuse("That stop time is too far away. Choose no stop time instead.")

      true ->
        {:ok, {:at, stop_at}}
    end
  end

  defp refuse(message), do: Lock.refuse(message)
end
