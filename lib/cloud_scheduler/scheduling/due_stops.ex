defmodule CloudScheduler.Scheduling.DueStops do
  @moduledoc "Turns runs whose time has come into stops to send."

  alias CloudScheduler.{Inventory, Repo, Scheduling}
  alias CloudScheduler.Scheduling.Transitions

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
        {:ok, Transitions.request_stop(run, Inventory.get_instance!(run.instance_id), now, nil)}
      end
    end)
  end
end
