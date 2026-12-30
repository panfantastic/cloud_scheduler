defmodule CloudScheduler.Inventory.Poller do
  @moduledoc """
  Reads whole regions, as the safety net for events that never arrive.

  A region is due when nothing has been heard from it for the quiet period, or
  when it hasn't been polled for an hour. Failed polls count as polls, so a
  region that can't be read is tried again after the next quiet period.
  """

  require Logger

  alias CloudScheduler.{Clock, Inventory, Metrics, Provider, Repo, Settings}
  alias CloudScheduler.Inventory.Observer

  @concurrency 8
  @timeout :timer.seconds(45)

  # Ticks are a minute apart but never exactly, so a region that will be due
  # within half a minute is due now. Otherwise 7 minutes would often become 8.
  @slack 30

  @doc "Polls the regions that are due."
  def poll_due(scope \\ :all) do
    now = Clock.now()

    poll(
      for {account, region} <- regions(scope), due?(account, region, now), do: {account, region}
    )
  end

  @doc "Polls every region. Done when the app starts."
  def poll_all(scope \\ :all), do: poll(regions(scope))

  @doc "Polls one account's regions, with new credentials."
  def check(account) do
    Provider.renew_credentials(account)
    poll_account(account)
  end

  def poll_account(account), do: poll(for region <- account.regions, do: {account, region})

  defp regions(scope) do
    for account <- Inventory.list_accounts!(),
        scope in [:all, account.id],
        region <- account.regions,
        do: {account, region}
  end

  defp due?(account, region, now) do
    case Enum.find(account.region_statuses, &(&1.region == region)) do
      %{last_polled_at: %DateTime{} = polled} = status ->
        # After a failure, events about single instances don't make up for the poll.
        event = if status.last_error, do: polled, else: status.last_event_at || polled
        heard = Enum.max([polled, event], DateTime)

        passed?(heard, Settings.quiet_poll_minutes(), now) or
          passed?(polled, Settings.full_poll_minutes(), now)

      _never_polled ->
        true
    end
  end

  defp passed?(since, minutes, now) do
    DateTime.diff(now, since, :second) >= minutes * 60 - @slack
  end

  defp poll([]), do: :ok

  # Clouds are read side by side, so that a slow account doesn't hold up the
  # others. The results are saved one at a time.
  defp poll(regions) do
    read_at = Clock.now()

    regions
    |> Task.async_stream(&read/1,
      max_concurrency: @concurrency,
      timeout: @timeout,
      on_timeout: :kill_task
    )
    |> Enum.zip(regions)
    |> Enum.each(fn {result, {account, region}} -> save(account, region, result, read_at) end)

    Inventory.broadcast_change()
  end

  defp read({account, region}), do: Provider.list_instances(account, region)

  defp save(account, region, {:ok, {:ok, infos}}, read_at) do
    :ok = Observer.region_read(account, region, infos, read_at)
    record(account, region, read_at, nil)
  end

  defp save(account, region, failure, read_at) do
    error =
      case failure do
        {:ok, {:error, error}} ->
          to_string(error)

        {:exit, _timeout} ->
          # It was cut off before it could be counted.
          Metrics.count(:aws_requests_total, [account.account_ref, :list_instances, :error])
          "AWS took too long to answer. The app keeps trying."
      end

    Logger.warning("Can't read #{account.name} #{region}: #{error}")
    record(account, region, read_at, error)
  end

  # Two polls of a region can overlap when someone asks for one. The later one counts.
  defp record(account, region, read_at, error) do
    {:ok, _} =
      Repo.transaction(fn ->
        statuses = Inventory.get_account!(account.id, load: :region_statuses).region_statuses
        later? = &(&1.last_polled_at != nil and DateTime.after?(&1.last_polled_at, read_at))

        unless Enum.any?(statuses, &(&1.region == region and later?.(&1))) do
          Inventory.record_poll!(account.id, region, read_at, error)
        end
      end)
  end
end
