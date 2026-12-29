defmodule CloudScheduler.Inventory.Differences do
  @moduledoc """
  What a reading shows that the app didn't know and didn't do itself: a new instance, one
  that was terminated, and a managed one that was started or stopped outside the app.
  """

  alias CloudScheduler.{Scheduling, Settings}
  alias CloudScheduler.Scheduling.Transitions

  @on [:pending, :running]
  @off [:stopping, :stopped]
  @over [:shutting_down, :terminated, :gone]

  # Giving up waits for a tick, and that can come a little late.
  @slack 2

  @doc """
  The line for the account's log, or nil. `known` is the instance as it was before, or nil.
  Call it before the run is brought in line.
  """
  def find(instance, known, read_at) do
    if kind = kind(instance, known) do
      run = Scheduling.get_open_run!(instance.id)

      if unexpected?(kind, run) and not on_its_way?(kind, run, known) do
        %{
          kind: kind,
          region: instance.region,
          instance_id: instance.external_id,
          detail: to_string(instance.observed_state),
          not_before: if(kind != :found, do: known.last_seen_at),
          received_at: read_at,
          note: note(kind, instance, run)
        }
      end
    end
  end

  defp kind(_instance, nil), do: :found

  defp kind(%{observed_state: state}, %{observed_state: was})
       when was in @over and state in @over,
       do: nil

  defp kind(_instance, %{observed_state: :gone}), do: :found
  defp kind(%{observed_state: state}, _known) when state in @over, do: :terminated

  defp kind(%{managed: true, controllable: true, observed_state: state}, %{observed_state: was}) do
    cond do
      was in @off and state in @on -> :started
      was in @on and state in @off -> :stopped
      true -> nil
    end
  end

  defp kind(_instance, _known), do: nil

  # With a run the app has asked for the start itself, and otherwise knows of none.
  defp unexpected?(:started, run), do: run == nil

  defp unexpected?(:stopped, %{status: status} = run) when status in [:stopping, :stop_failed],
    do: Transitions.stop_reason(run) == :external_stop

  defp unexpected?(:stopped, run), do: run == nil or run.status == :running
  defp unexpected?(_kind, _run), do: true

  # The app sent it, and then gave up on it or had its account switched off. Whatever was
  # still the old way for some time after that has been changed by someone else.
  defp on_its_way?(kind, nil, known) when kind in [:started, :stopped] do
    action = if kind == :started, do: :start, else: :stop

    with [run] <- Scheduling.list_runs!(known.id, query: [limit: 1], load: :power_actions),
         sent when sent != nil <-
           Enum.find(run.power_actions, &(&1.action == action and &1.attempts > 0)) do
      sent.status not in [:done, :dry_run] and
        DateTime.diff(known.last_seen_at, sent.timed_from) <=
          (Settings.action_give_up_minutes() + @slack) * 60
    else
      _none -> false
    end
  end

  defp on_its_way?(_kind, _run, _known), do: false

  defp note(:terminated, _instance, nil), do: "Nothing. It had no run to end."
  defp note(:terminated, _instance, _run), do: "The app ended its run."
  defp note(:stopped, _instance, nil), do: "Nothing. It had no run to end."

  defp note(:stopped, %{observed_state: :stopping}, %{status: status}) when status != :running,
    do: "The app ends its run once it is off."

  defp note(:stopped, _instance, _run), do: "The app ended its run."
  defp note(:started, _instance, _run), do: "The app gave it a stop time."

  defp note(:found, %{observed_state: state}, _run) when state in @over,
    do: "Nothing. It was terminated before the app first looked."

  defp note(:found, %{managed: false}, _run),
    do: "It isn't managed, so the app leaves it alone."

  defp note(:found, %{controllable: false}, _run),
    do:
      "It is managed, but it is a kind that the app can't stop and start, so it leaves it alone."

  defp note(:found, %{observed_state: state}, _run) when state in @on,
    do: "It is managed and on, so the app gave it a stop time."

  defp note(:found, _instance, _run),
    do: "It is managed, so it can be started and scheduled here."
end
