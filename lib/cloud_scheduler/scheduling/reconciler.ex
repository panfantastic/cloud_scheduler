defmodule CloudScheduler.Scheduling.Reconciler do
  @moduledoc """
  Brings an instance's run in line with what was just read from its cloud, which
  always wins. `CloudScheduler.Inventory.Observer` calls it for every reading, in
  the transaction that saves it.
  """

  alias CloudScheduler.{Scheduling, Settings}
  alias CloudScheduler.Scheduling.{Lock, Subscriptions, Transitions}

  @on [:pending, :running]
  @off [:stopping, :stopped]

  @doc """
  `known` is the instance as it was before, or nil. `event_at` is the time of the
  event that prompted the reading, if one did.
  """
  def observed(instance, known, read_at, event_at) do
    run = Scheduling.get_open_run!(instance.id)

    cond do
      instance.observed_state in [:shutting_down, :terminated, :gone] ->
        run && Transitions.finish(run, instance, :gone, read_at)
        Lock.clear(instance)
        Subscriptions.clear(instance.id)

      not (instance.managed and instance.controllable) ->
        run && Transitions.finish(run, instance, :unmanaged, read_at)
        # Nobody could end it, because the app has no controls for the instance now.
        Lock.clear(instance)
        Subscriptions.clear(instance.id)

      run ->
        continue(run, instance, read_at)

      instance.observed_state in @on ->
        Transitions.adopt(instance, on_since(known, read_at, event_at))

      # Its run was over before it had stopped, such as when the account was switched off.
      instance.observed_state == :stopped and known != nil and known.observed_state != :stopped ->
        Lock.stopped(instance.id)
        Subscriptions.stopped(instance.id)

      true ->
        :ok
    end
  end

  defp continue(%{status: :running} = run, %{observed_state: state} = instance, read_at)
       when state in @off,
       do: Transitions.finish(run, instance, :external_stop, read_at)

  defp continue(run, %{observed_state: :running} = instance, _read_at),
    do: Transitions.started(run, instance)

  defp continue(%{status: status} = run, %{observed_state: :stopped} = instance, read_at)
       when status in [:stopping, :stop_failed] do
    # The cloud can be slow to show a start, so this may be from before it.
    unless Transitions.start_unconfirmed?(run) do
      Transitions.finish(run, instance, Transitions.stop_reason(run), read_at)
    end
  end

  defp continue(_run, _instance, _read_at), do: :ok

  # The event says when the instance came on, unless it is an old one that was
  # delivered late: the instance was still off when it was last read. One that was
  # never read can't have been on for longer than the time between full polls.
  defp on_since(%{observed_state: state, last_seen_at: seen_off}, read_at, %DateTime{} = event_at)
       when state in @off do
    event_at |> later(seen_off) |> earlier(read_at)
  end

  defp on_since(nil, read_at, %DateTime{} = event_at) do
    last_poll = DateTime.shift(read_at, minute: -Settings.full_poll_minutes())
    event_at |> later(last_poll) |> earlier(read_at)
  end

  defp on_since(_known, read_at, _event_at), do: read_at

  defp later(a, b), do: Enum.max([a, b], DateTime)
  defp earlier(a, b), do: Enum.min([a, b], DateTime)
end
