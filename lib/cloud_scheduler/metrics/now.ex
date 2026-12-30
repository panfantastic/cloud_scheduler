defmodule CloudScheduler.Metrics.Now do
  @moduledoc "How things are at this moment, for `CloudScheduler.Metrics`."

  alias CloudScheduler.{Clock, Inventory, Repo, Settings}

  # Seconds. A stop is begun within this time of being due, if all is well.
  @overdue 60

  @states [:pending, :running, :stopping, :stopped]

  @doc "The labels that say which account it is. AWS knows it by its ID, and people by its name."
  def labels(account), do: [account: account.name, account_id: account.account_ref]

  @doc "The metrics that aren't counted. Those for a region are only there while its account is on."
  def gauges(accounts, started) do
    now = Clock.now()

    instances =
      Enum.group_by(Inventory.list_instances!(%{}, load: [open_run: :power_actions]), &key/1)

    regions =
      for %{status: :on} = account <- accounts, region <- Enum.uniq(account.regions) do
        %{
          labels: labels(account) ++ [region: region],
          account: account,
          status: Enum.find(account.region_statuses, &(&1.region == region)),
          instances: Map.get(instances, {account.id, region}, [])
        }
      end

    of_app(started) ++ of_instances(regions, now) ++ of_regions(regions)
  end

  defp key(instance), do: {instance.account_id, instance.region}

  defp of_app(started) do
    [
      gauge(:build_info, "The app's version. Always 1.", [
        {[version: Application.spec(:cloud_scheduler, :vsn)], 1}
      ]),
      gauge(
        :power_actions_live,
        "1 if the app really starts and stops instances, and 0 in a dry run.",
        [{[], number(Settings.power_actions_live?())}]
      ),
      gauge(:start_time_seconds, "When the app started, as a Unix time.", [{[], started}]),
      gauge(:memory_bytes, "The memory that the app uses, as Erlang counts it.", [
        {[], :erlang.memory(:total)}
      ]),
      gauge(:database_bytes, "The size of the database's files.", [{[], database_bytes()}])
    ]
  end

  defp database_bytes do
    file = Keyword.fetch!(Repo.config(), :database)

    Enum.sum(
      for path <- [file, file <> "-wal"], {:ok, %{size: size}} <- [File.stat(path)], do: size
    )
  end

  defp of_instances(regions, now) do
    states =
      for region <- regions, state <- @states do
        {region.labels ++ [state: state],
         Enum.count(region.instances, &(&1.observed_state == state))}
      end

    [
      gauge(:instances, "Managed instances, by what AWS last said about them.", states),
      count(regions, :instances_locked, "Managed instances that someone has locked.", fn i ->
        i.locked_by_id != nil
      end),
      count(
        regions,
        :instances_kept_on,
        "Managed instances that are on without a stop time.",
        &match?(%{open_run: %{status: :running, stop_mode: :indefinite}}, &1)
      ),
      count(
        regions,
        :instances_stop_failed,
        "Managed instances that are still on because the app gave up on stopping them.",
        &match?(%{open_run: %{status: :stop_failed}}, &1)
      ),
      count(
        regions,
        :instances_stop_overdue,
        "Managed instances that are still on over a minute after their stop was due or asked for.",
        &(&1.observed_state == :running and overdue?(&1.open_run, now))
      )
    ]
  end

  defp overdue?(%{status: :running, stop_mode: :at, stop_at: at}, now),
    do: DateTime.diff(now, at) > @overdue

  # AWS refuses it, or doesn't answer. After some minutes the app gives up, and it has failed.
  defp overdue?(%{status: :stopping} = run, now) do
    stops = for %{action: :stop, requested_at: at} <- run.power_actions, do: at
    due = Enum.max(stops, DateTime, fn -> now end)
    due = if run.stop_at, do: Enum.min([due, run.stop_at], DateTime), else: due
    DateTime.diff(now, due) > @overdue
  end

  defp overdue?(_run, _now), do: false

  defp of_regions(regions) do
    [
      gauge(
        :region_last_heard_timestamp_seconds,
        "When AWS last told the app about the region, by a poll or an event, as a Unix time. 0 if never.",
        for(region <- regions, do: {region.labels, heard(region.status)})
      ),
      gauge(
        :region_error,
        "1 if the app couldn't read the region the last time it tried.",
        for(
          region <- regions,
          do: {region.labels, number(region.status && region.status.last_error)}
        )
      ),
      gauge(
        :queue_error,
        "1 if the app can't read the region's event queue. Only for accounts with one.",
        for %{account: %{event_queue_name: queue}} = region when queue != nil <- regions do
          {region.labels, number(region.status && region.status.queue_error)}
        end
      )
    ]
  end

  defp heard(nil), do: 0

  defp heard(status) do
    [status.last_read_at, status.last_event_at]
    |> Enum.reject(&is_nil/1)
    |> Enum.map(&DateTime.to_unix/1)
    |> Enum.max(fn -> 0 end)
  end

  defp gauge(name, help, samples), do: {name, :gauge, help, samples}

  defp count(regions, name, help, fun),
    do: gauge(name, help, for(r <- regions, do: {r.labels, Enum.count(r.instances, fun)}))

  defp number(value), do: if(value, do: 1, else: 0)
end
