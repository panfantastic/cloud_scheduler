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
        instance = Inventory.get_instance!(run.instance_id)

        run =
          cond do
            Transitions.late?(run, now) -> Transitions.late(run, instance, now)
            untold_holder?(run, instance) -> Transitions.still_to_tell(run, instance, now)
            true -> run
          end

        {:ok, Transitions.request_stop(run, instance, now, nil)}
      end
    end)
  end

  # Slack was down, or there was no time to tell them.
  defp untold_holder?(run, %{locked_by_id: id}), do: id != nil and run.told_holder_id != id
end
