defmodule CloudScheduler.Scheduling.DueSchedules do
  @moduledoc """
  Starts the instances whose scheduled time has come.

  Only the latest time counts, so after downtime one start is made up and not
  several, and only if its own stop time is still ahead. A schedule that starts once
  is removed when that is over. One in an account that is switched off waits, and what
  it missed counts as downtime.
  """

  alias CloudScheduler.{Batch, Inventory, Repo, Scheduling}
  alias CloudScheduler.Inventory.Observer
  alias CloudScheduler.Scheduling.{Commands, Occurrence, Transitions}

  def run(now, scope \\ :all) do
    {over, schedules} =
      Enum.split_with(
        all(scope),
        &Occurrence.over?(&1, now)
      )

    # One that was edited a moment ago stays, and that is a refusal here.
    Enum.each(over, &Scheduling.expire_schedule(&1, &1.last_fired_for))

    due =
      for schedule <- schedules,
          schedule.instance.account.status == :on,
          time = due_time(schedule, now),
          do: {schedule, time}

    # Two schedules of one instance take turns.
    due
    |> Enum.group_by(fn {schedule, _time} -> schedule.instance_id end)
    |> Batch.each(fn {instance_id, due} -> fire_all(instance_id, due, now) end)
  end

  @doc "When the next one is due after `now`, or nil."
  def next(now, scope \\ :all) do
    all(scope)
    |> Enum.filter(&(&1.instance.account.status == :on))
    |> Enum.map(&Occurrence.next(&1, now))
    |> Enum.reject(&is_nil/1)
    |> Enum.min(DateTime, fn -> nil end)
  end

  defp all(scope),
    do: Scheduling.list_all_schedules!([load: [instance: :account]] ++ Inventory.only(scope))

  defp due_time(schedule, now) do
    time = Occurrence.latest(schedule, now)
    if time && DateTime.after?(time, schedule.last_fired_for), do: time
  end

  defp fire_all(instance_id, due, now) do
    # What the app last saw can be minutes old, and here it decides what happens.
    read = instance_id |> Inventory.get_instance!(load: :account) |> Observer.read()
    Enum.each(due, fn {schedule, time} -> fire(schedule, time, now, read) end)
  end

  defp fire(schedule, time, now, read) do
    stop_at = Occurrence.stop(schedule, time)

    Repo.transact(fn ->
      instance = Inventory.get_instance!(schedule.instance_id)

      with {:ok, schedule} <- claim(schedule, time, instance, read) do
        if Commands.can_control(instance) == :ok and DateTime.after?(stop_at, now),
          do: start(schedule, instance, time, stop_at, now),
          else: {:ok, :skipped}
      end
    end)
  end

  # An instance that is believed to be on but can't be read may be off. Its run gets
  # the new stop, and the schedule stays due until a reading has settled it.
  defp claim(schedule, time, instance, {:error, _error})
       when instance.observed_state in [:pending, :running] do
    case Scheduling.get_schedule(schedule.id) do
      {:ok, %{last_fired_for: same} = current} when same == schedule.last_fired_for ->
        {:ok, current}

      _changed ->
        {:error, {:changed, time}}
    end
  end

  defp claim(schedule, time, _instance, _read), do: Scheduling.mark_fired(schedule, time)

  defp start(schedule, instance, time, stop_at, now) do
    run = Commands.open_run(instance, now)
    stop = {:at, stop_at}

    cond do
      run == nil ->
        {:ok, Transitions.scheduled_start(instance, schedule, time, now, stop)}

      Commands.on_its_way_off?(run, instance) ->
        Transitions.finish(run, instance, Transitions.stop_reason(run), now)
        {:ok, Transitions.scheduled_start(instance, schedule, time, now, stop)}

      # The cloud hasn't reacted to the stop yet. Undoing the mark leaves the
      # schedule due, so the next tick tries again.
      run.status == :stopping ->
        {:error, :still_on}

      true ->
        Transitions.start_afresh(run, now)
        {:ok, Transitions.adjust(run, instance, Transitions.at_least(run, stop), now, nil)}
    end
  end
end
