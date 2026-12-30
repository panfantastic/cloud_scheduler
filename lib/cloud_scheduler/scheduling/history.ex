defmodule CloudScheduler.Scheduling.History do
  @moduledoc "How long the runs that are over are kept. SPEC.md, section 4."

  require Ash.Query

  alias CloudScheduler.{Clock, Settings}
  alias CloudScheduler.Scheduling.Run

  @doc "Removes the runs that ended too long ago, and with them what was done to them."
  def tidy do
    old = DateTime.shift(Clock.now(), day: -Settings.run_history_days())

    Run
    |> Ash.Query.filter(status not in ^Run.open_statuses() and ended_at < ^old)
    |> Ash.bulk_destroy!(:destroy, %{}, strategy: [:atomic, :atomic_batches, :stream])

    :ok
  end
end
