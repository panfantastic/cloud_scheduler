defmodule CloudScheduler.Scheduling.DueStops do
  @moduledoc "Turns runs whose time has come into stops to send."

  alias CloudScheduler.{Inventory, Repo, Scheduling}
  alias CloudScheduler.Scheduling.Transitions

  # Seconds. A stop that begins later than this is one that people are told about.
  @late 60

  def run(now, scope \\ :all) do
    case Scheduling.list_due_runs!(now, Inventory.only(scope)) do
      [] ->
        :ok

      runs ->
        Enum.each(runs, &begin(&1, now))
        Inventory.broadcast_change()
    end
  end

  defp begin(run, now) do
    Repo.transact(fn ->
      # One conditional update, so an extension that was saved first wins.
      with {:ok, run} <- Scheduling.begin_due_stop(run, now) do
        instance = Inventory.get_instance!(run.instance_id)

        run =
          if late?(run, now),
            do: Transitions.late(run, instance, now),
            else: run

        {:ok, Transitions.request_stop(run, instance, now, nil)}
      end
    end)
  end

  defp late?(%{stop_at: stop_at, came_on_at: on}, now),
    do: DateTime.diff(now, Enum.max([stop_at, on || stop_at], DateTime)) > @late
end
