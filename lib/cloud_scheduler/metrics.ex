defmodule CloudScheduler.Metrics do
  @moduledoc """
  Totals for Prometheus. SPEC.md, section 7.

  What happens is counted here in memory, from when the app starts. How things are now is
  read from the database when someone asks: see `CloudScheduler.Metrics.Now`. There is
  nothing about single instances or people, so that the list stays short and harmless.

  Counting costs next to nothing. While this process doesn't run, because nobody has asked
  for metrics, it does nothing at all.
  """

  use GenServer

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.EventQueues
  alias CloudScheduler.Metrics.{Now, Text}

  @table __MODULE__

  # Each with its help, its labels but for the outcome, and every outcome. So all of them
  # are there from the start, at 0. An `account_id` gets the account's name when asked.
  @counters [
    actions_total:
      {"Starts and stops that are over. Failed ones were given up on, and cancelled ones were overtaken by something else.",
       [:account_id, :action], [:done, :failed, :cancelled, :dry_run]},
    aws_requests_total:
      {"Requests to EC2, each with the role of its account.", [:account_id, :operation],
       [:ok, :error]},
    queue_reads_total:
      {"Tries to read an event queue. Each waits up to 20 seconds for events.", [:queue],
       [:ok, :error]},
    events_total:
      {"Events that arrived, by what the app did with them. Without an account if it isn't one of the app's.",
       [:account_id], [:read, :ignored, :failed, :dropped]},
    slack_messages_total: {"Tries to send a message on Slack.", [:to], [:sent, :failed]}
  ]

  # Each with its help, its label if it has one, and the upper bounds in seconds.
  @histograms [
    action_delay_seconds:
      {"From when a start or stop was due or asked for until AWS accepted it.", :action,
       [5, 15, 30, 60, 120, 300, 900, 3600]},
    event_delay_seconds:
      {"From when something happened in AWS until the app had handled its event.", nil,
       [1, 2, 5, 10, 30, 60, 300, 900]},
    http_request_duration_seconds:
      {"How long the app took to answer a page or an API request.", :status,
       [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5]},
    live_event_duration_seconds:
      {"How long the app took to handle a click or typing on an open page.", nil,
       [0.005, 0.01, 0.025, 0.05, 0.1, 0.25, 0.5, 1, 2.5, 5]},
    database_query_duration_seconds:
      {"How long a query took, with the wait for its turn.", nil,
       [0.0005, 0.001, 0.005, 0.01, 0.05, 0.1, 0.5, 1, 5]}
  ]

  @watched [
    [:phoenix, :endpoint, :stop],
    [:phoenix, :live_view, :handle_event, :stop],
    [:phoenix, :live_component, :handle_event, :stop],
    [:cloud_scheduler, :repo, :query]
  ]

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    Process.flag(:trap_exit, true)
    :ets.new(@table, [:named_table, :public, write_concurrency: true])
    :ets.insert(@table, {:started, System.system_time(:second)})
    :telemetry.detach(__MODULE__)
    :ok = :telemetry.attach_many(__MODULE__, @watched, &__MODULE__.watched/4, nil)
    {:ok, nil}
  end

  @impl true
  def terminate(_reason, _state), do: :telemetry.detach(__MODULE__)

  @doc "Whether anyone wants metrics. Ask first, where it takes work to know what to count."
  def on?, do: :ets.whereis(@table) != :undefined

  @doc "Counts one more. The labels are in the order of the list above, with the outcome last."
  @spec count(atom(), [term()]) :: :ok
  def count(name, labels), do: add({name, labels}, 1)

  @doc "Notes how long something took, in seconds."
  @spec took(atom(), term(), number()) :: :ok
  def took(name, label, seconds) do
    {_help, _label, bounds} = Keyword.fetch!(@histograms, name)
    # A clock elsewhere can be ahead of ours.
    seconds = max(seconds, 0)
    add({name, label, Enum.find(bounds, :more, &(seconds <= &1))}, 1)
    add({name, label, :sum}, round(seconds * 1_000_000))
  end

  defp add(key, by) do
    if on?(), do: :ets.update_counter(@table, key, by, {key, 0})
    :ok
  rescue
    # It ended just now.
    ArgumentError -> :ok
  end

  @doc false
  def watched([:phoenix, :endpoint, :stop], %{duration: duration}, %{conn: conn}, _config),
    do: took(:http_request_duration_seconds, "#{div(conn.status || 500, 100)}xx", s(duration))

  def watched([:phoenix | _], %{duration: duration}, _meta, _config),
    do: took(:live_event_duration_seconds, nil, s(duration))

  def watched([_app, :repo, :query], times, _meta, _config),
    do: took(:database_query_duration_seconds, nil, s(Map.get(times, :total_time, 0)))

  defp s(native), do: System.convert_time_unit(native, :native, :microsecond) / 1_000_000

  @doc "All of them, as the text that Prometheus reads. Raises if the database can't be read."
  @spec text() :: iodata()
  def text do
    accounts = Inventory.list_kept_accounts!()
    noted = @table |> :ets.tab2list() |> Map.new()

    Text.render(
      Now.gauges(accounts, noted.started) ++
        Enum.map(@counters, &counter(&1, noted, accounts)) ++
        Enum.map(@histograms, &histogram(&1, noted))
    )
  end

  defp counter({name, {help, labels, outcomes}}, noted, accounts) do
    counted = for {{^name, values}, _n} <- noted, do: Enum.drop(values, -1)

    samples =
      for values <- Enum.uniq(expected(name, accounts) ++ Enum.sort(counted)),
          named = named(labels, values, accounts),
          outcome <- outcomes do
        {named ++ [outcome: outcome], Map.get(noted, {name, values ++ [outcome]}, 0)}
      end

    {name, :counter, help, samples}
  end

  defp expected(:actions_total, accounts),
    do: for(%{account_ref: ref} <- accounts, action <- [:start, :stop], do: [ref, action])

  defp expected(:aws_requests_total, accounts) do
    for %{account_ref: ref} <- accounts,
        operation <- [:list_instances, :get_instance, :start, :stop],
        do: [ref, operation]
  end

  defp expected(:events_total, accounts),
    do: [[nil] | for(%{account_ref: ref} <- accounts, do: [ref])]

  defp expected(:slack_messages_total, _accounts), do: [[:channel], [:user]]
  defp expected(:queue_reads_total, _accounts), do: for(q <- EventQueues.all(), do: [q.arn])

  # Nil for an account that isn't there: one that was removed, or that someone is only
  # trying out in the form.
  defp named([:account_id | labels], [ref | values], accounts) do
    case Enum.find(accounts, &(&1.account_ref == ref)) do
      nil when ref == nil -> [account: "", account_id: ""] ++ Enum.zip(labels, values)
      nil -> nil
      account -> Now.labels(account) ++ Enum.zip(labels, values)
    end
  end

  defp named(labels, values, _accounts), do: Enum.zip(labels, values)

  defp histogram({name, {help, label, bounds}}, noted) do
    seen = for {{^name, value, _part}, _n} <- noted, uniq: true, do: value

    values =
      case label do
        nil -> [nil]
        :action -> [:start, :stop]
        :status -> Enum.uniq(~w(2xx 3xx 4xx 5xx) ++ Enum.sort(seen))
      end

    samples =
      for value <- values do
        # Each bucket also has what is in the ones before it.
        {buckets, count} =
          Enum.map_reduce(bounds ++ [:more], 0, fn bound, before ->
            sum = before + Map.get(noted, {name, value, bound}, 0)
            {{if(bound == :more, do: "+Inf", else: bound), sum}, sum}
          end)

        sum = Map.get(noted, {name, value, :sum}, 0) / 1_000_000
        {if(label, do: [{label, value}], else: []), buckets, sum, count}
      end

    {name, :histogram, help, samples}
  end
end
