defmodule CloudScheduler.Scheduling.AlertDelivery do
  @moduledoc """
  Sends alerts, each by itself, so that one that has to wait doesn't hold up the others.
  SPEC.md, section 6.

  Slack can ask an alert to wait for its turn. After a wait it is looked at afresh, so that
  nothing is sent about a stop that was moved meanwhile. What arrived is saved before it waits.
  """

  require Logger

  alias CloudScheduler.{Clock, Inventory, Metrics, Notifier, Repo, Scheduling, Settings}
  alias CloudScheduler.Notifier.{Message, Turns}
  alias CloudScheduler.Scheduling.{StopAlert, Warnings}

  @registry __MODULE__.Registry
  # Milliseconds. After that the page says that Slack makes it wait.
  @long_wait 25_000

  @typedoc "One run's stop, and its channels or one person."
  @type key :: {run_id :: String.t(), DateTime.t(), :channels | {:person, String.t()}}

  def registry, do: {Registry, keys: :unique, name: @registry}

  @doc "Starts those that aren't under way, and returns their processes without waiting."
  @spec start([key()]) :: [pid()]
  def start(keys) do
    for key <- Enum.uniq(keys), not under_way?(key) do
      {:ok, pid} =
        Task.Supervisor.start_child(CloudScheduler.TaskSupervisor, fn ->
          # Two looks can have found the same one.
          with {:ok, _} <- Registry.register(@registry, key, nil) do
            # When the app stops, it has time to save what has just arrived.
            Process.flag(:trap_exit, true)
            deliver(key, now_ms(), %{})
            broadcast()
          end
        end)

      pid
    end
  end

  @spec under_way?(key()) :: boolean()
  def under_way?(key), do: Registry.lookup(@registry, key) != []

  # `held` has those that were tried and may not go yet: whether Slack makes them wait or they
  # failed, until when, and why.
  defp deliver(key, began, held) do
    now = Clock.now()
    alerts = for {_run, to} = alert <- due(key, now), into: %{}, do: {to, alert}

    held = Map.take(held, Map.keys(alerts))
    ready = for {to, alert} <- alerts, not held?(held[to]), do: alert

    cond do
      ready != [] ->
        send_ready(key, began, ready, now, held)

      # Those that failed are found again by the look each minute.
      Enum.any?(held, &waits?/1) ->
        pause(held)
        deliver(key, began, held)

      # Or there are none left: told, moved, stopped or unlocked meanwhile.
      true ->
        :ok
    end
  end

  defp due({run_id, _stop_at, _whom} = key, now) do
    for alert <- Warnings.due(now, query: [filter: [id: run_id]]),
        Warnings.key(alert) == key,
        do: alert
  end

  # Asked just before it goes. Meanwhile the stop time can have passed or been moved, or someone
  # has stopped or unlocked the instance.
  defp still?({run, _to} = alert) do
    alert
    |> Warnings.key()
    |> due(Clock.now())
    |> Enum.any?(fn {now, _to} ->
      {now.status, now.late_stop_at} == {run.status, run.late_stop_at}
    end)
  end

  defp held?(nil), do: false
  defp held?({_kind, until, _why}), do: until > now_ms()

  defp waits?({_to, {kind, _until, _why}}), do: kind == :busy

  # It looks again after a minute anyway, because the channels can have been changed. When the
  # app stops there is nothing to finish here.
  defp pause(held) do
    until = held |> Enum.map(fn {_to, {_kind, until, _why}} -> until end) |> Enum.min()

    receive do
      # Reading the database can end helpers of its own, which is normal.
      {:EXIT, _from, reason} when reason != :normal -> exit(reason)
    after
      (until - now_ms()) |> max(0) |> min(Settings.alert_ms(:look_again)) -> :ok
    end
  end

  defp send_ready(key, began, [{run, _to} | _] = ready, now, held) do
    outcomes = send_all(ready, now)
    told = for {_to, {:ok, name}} <- outcomes, do: name

    held =
      for {to, outcome} <- outcomes, reduce: held do
        held ->
          case outcome do
            {:ok, _name} ->
              Map.delete(held, to)

            {:error, failures} ->
              Map.put(held, to, {:failed, now_ms() + Settings.alert_ms(:look_again), failures})

            {:busy, {_kind, name} = target, ms, error} ->
              Map.put(held, to, {:busy, now_ms() + Turns.wait(target, ms), [{error, name}]})
          end
      end

    save(key, told != [], fn -> record(key, run, told, worth_saying(held, began), held, now) end)
    if Enum.any?(held, &waits?/1), do: deliver(key, began, held)
  end

  # Why they aren't there yet. A short wait for one's turn is nothing to worry about.
  defp worth_saying(held, began) do
    waits = for {_to, {:busy, until, _why}} <- held, do: until - began

    if waits != [] and Enum.max(waits) < @long_wait,
      do: [],
      else: Enum.flat_map(held, fn {_to, {_kind, _until, why}} -> why end)
  end

  # Side by side, and with a limit for a Slack that never answers.
  defp send_all(alerts, now) do
    alerts
    |> Enum.map(
      &Task.Supervisor.async_nolink(CloudScheduler.TaskSupervisor, fn ->
        # When the app stops, a message that is on its way is waited for.
        Process.flag(:trap_exit, true)
        send_one(&1, now)
      end)
    )
    |> Task.yield_many(timeout: Settings.warn_limit_ms(), on_timeout: :kill_task)
    |> Enum.zip_with(alerts, fn {_task, result}, {_run, to} = alert ->
      {to, outcome(alert, result)}
    end)
  end

  defp outcome(_alert, {:ok, outcome}), do: outcome

  defp outcome({_run, to}, {:exit, _logged}),
    do: {:error, [{"The app had a problem", names(to)}]}

  defp outcome({run, to}, nil) do
    # It was cut off before it could be counted.
    Metrics.count(:slack_messages_total, [
      if(match?({:person, _}, to), do: :user, else: :channel),
      :failed
    ])

    error = "Slack didn't answer in time"
    Logger.warning("Can't warn about #{run.instance.external_id}: #{error}")
    {:error, [{error, names(to)}]}
  end

  # It isn't known which of them it was.
  defp names({:channel, names}), do: Enum.join(names, " or ")
  defp names(_to), do: nil

  defp record({_id, _at, {:person, id}}, run, _told, errors, held, now) do
    case {map_size(held), errors} do
      {0, _} -> record_person(run, id, %{told_at: now, error: nil})
      {_, [{error, _name} | _]} -> record_person(run, id, %{error: error})
      {_, []} -> :ok
    end
  end

  # What arrived is remembered when another has to be tried again.
  defp record({_id, _at, :channels}, run, told, errors, held, now) do
    attrs = %{told_channels: run.told_channels ++ Enum.reject(told, &is_nil/1)}

    cond do
      held == %{} -> record(run, Map.merge(attrs, %{warned_at: now, warn_error: nil}))
      errors != [] -> record(run, Map.put(attrs, :warn_error, reasons(errors)))
      told != [] -> record(run, attrs)
      true -> :ok
    end
  end

  # Fails as stale when the stop was moved meanwhile, and then this alert is about a stop
  # that no longer counts.
  defp record(run, attrs), do: Scheduling.record_warning(run, run.stop_at, attrs)

  # Nor does it if the stop was moved. Whoever was told is remembered, also if their lock or
  # their subscription has ended meanwhile, so that they aren't told twice.
  defp record_person(run, id, attrs) do
    Repo.transact(fn ->
      now = Scheduling.get_run!(run.id)

      if now.stop_at == run.stop_at and (now.status == :running or now.late_stop_at != nil),
        do: Scheduling.record_personal_alert(Map.merge(attrs, %{run_id: run.id, user_id: id})),
        else: {:ok, run}
    end)
  end

  # An alert that arrived but can't be saved would be sent again and again. So it stays under
  # way until it is saved, or until nobody would be told any more.
  defp save({_id, stop_at, _whom} = key, arrived?, fun) do
    with {:again, why} <- try_to_save(fun) do
      Logger.error("Can't save what became of an alert: #{why}")

      Process.sleep(Settings.alert_ms(:save_again))

      if arrived? and DateTime.diff(Clock.now(), stop_at, :minute) <= Warnings.late_for(),
        do: save(key, arrived?, fun)
    end
  end

  defp try_to_save(fun) do
    case fun.() do
      {:error, error} -> if stale?(error), do: :ok, else: {:again, Exception.message(error)}
      _saved -> :ok
    end
  rescue
    error -> {:again, Exception.message(error)}
  end

  defp stale?(%{errors: errors}),
    do: Enum.any?(errors, &is_struct(&1, Ash.Error.Changes.StaleRecord))

  defp stale?(error), do: is_struct(error, Ash.Error.Changes.StaleRecord)

  # "Slack: channel_not_found (ops)". Two with the same reason are named together.
  defp reasons(failed) do
    failed
    |> Enum.group_by(&elem(&1, 0), &elem(&1, 1))
    |> Enum.map_join(", and ", fn
      {error, [nil]} -> error
      {error, names} -> "#{error} (#{Enum.join(names, ", ")})"
    end)
  end

  # Returns whom it reached, or that it has to wait, or each error and whom that was for.
  defp send_one({_run, :all_told}, _now), do: {:ok, nil}

  defp send_one({run, to} = alert, now) do
    message = StopAlert.message(run, role(run, to), now)
    message = %{message | still?: fn -> still?(alert) end}
    targets = targets(run, to)

    if Settings.power_actions_live?() do
      first_that_works(targets, message)
    else
      Logger.info("Dry run: would warn #{inspect(targets)}: #{Message.to_text(message)}")
      {:ok, targets |> List.first({nil, nil}) |> elem(1)}
    end
  end

  defp role(run, {:person, id}), do: run |> Warnings.person(id) |> elem(1)
  defp role(_run, _channels), do: :channel

  defp targets(run, {:person, id}), do: [{:user, elem(Warnings.person(run, id), 0).email}]
  defp targets(_run, {:channel, names}), do: for(name <- names, do: {:channel, name})

  defp first_that_works([], _message),
    do: {:error, [{"There is no Slack channel for this instance", nil}]}

  defp first_that_works(targets, message) do
    Enum.reduce_while(targets, {:error, []}, fn {_kind, name} = target, {:error, failures} ->
      case Notifier.try_message(target, message) do
        :ok ->
          {:halt, {:ok, name}}

        {:busy, ms, error} ->
          {:halt, {:busy, target, ms, error}}

        # It is neither told nor a failure. What has happened is told once the stop has begun.
        :too_late ->
          {:halt, {:error, failures}}

        {:error, error} ->
          Logger.warning("Can't warn #{name} on Slack: #{error}")
          {:cont, {:error, failures ++ [{error, name}]}}
      end
    end)
  end

  # Once for those that end together, because each open page then reads its list again.
  defp broadcast do
    with {:ok, _} <- Registry.register(@registry, :broadcast, nil) do
      Process.sleep(Settings.alert_ms(:gather))
      Registry.unregister(@registry, :broadcast)
      Inventory.broadcast_change()
    end
  end

  defp now_ms, do: System.monotonic_time(:millisecond)
end
