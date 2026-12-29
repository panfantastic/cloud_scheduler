defmodule CloudScheduler.Inventory.Observer do
  @moduledoc """
  Saves what was read from a cloud.

  `read_at` is when the read began. An instance that has been read more recently
  is left alone, so a slow poll can't undo what an event has shown since.

  Each instance's run is brought in line in the same transaction. What the app didn't
  expect goes into the account's log after that, unless an event told it, which has a line
  of its own.
  """

  alias CloudScheduler.{Clock, Inventory, Provider, Repo}
  alias CloudScheduler.Inventory.{Differences, EventLog}
  alias CloudScheduler.Scheduling.Reconciler

  @doc "Reads one instance, which has its account loaded, from its cloud and saves it."
  def read(%{account: %{status: status}}) when status != :on,
    do: {:error, "The account is switched off."}

  def read(instance) do
    read_at = Clock.now()

    case Provider.get_instance(instance) do
      {:ok, info} ->
        transaction(instance.account, :app, &save_one(&1, info, read_at, nil))

      {:error, :not_found} ->
        transaction(
          instance.account,
          :app,
          &missing(&1, instance.region, instance.external_id, read_at)
        )

      error ->
        error
    end
  end

  @doc "Saves a whole region. Instances that weren't returned are gone."
  def region_read(account, region, infos, read_at) do
    transaction(account, :poll, fn account ->
      known = known(account, region)
      saved = Enum.map(infos, &save(account, &1, known[&1.external_id], read_at, nil))

      returned = MapSet.new(infos, & &1.external_id)

      gone =
        for {external_id, instance} <- known, external_id not in returned do
          gone(instance, read_at)
        end

      last_read = last_read(account, region)

      if last_read == nil or DateTime.after?(read_at, last_read),
        do: Inventory.record_read!(account.id, region, read_at)

      new_since(saved ++ gone, last_read)
    end)
  end

  @doc "Saves one instance that an event was about. `event_at` is when it happened."
  def instance_read(account, info, read_at, event_at) do
    transaction(account, :event, &save_one(&1, info, read_at, since_on(event_at, &1)))
  end

  @doc "The same, when the cloud says that the instance doesn't exist."
  def instance_missing(account, region, external_id, read_at),
    do: transaction(account, :event, &missing(&1, region, external_id, read_at))

  defp save_one(account, info, read_at, event_at) do
    [save(account, info, known(account, info.region)[info.external_id], read_at, event_at)]
  end

  defp missing(account, region, external_id, read_at) do
    if instance = known(account, region)[external_id], do: [gone(instance, read_at)], else: []
  end

  # On the first look at a region everything in it is new, and that is no news.
  defp new_since(lines, nil), do: Enum.reject(lines, &match?(%{kind: :found}, &1))

  defp new_since(lines, last_read) do
    Enum.map(lines, fn
      %{kind: :found} = line -> %{line | not_before: last_read}
      line -> line
    end)
  end

  defp last_read(account, region) do
    status = Enum.find(account.region_statuses, &(&1.region == region))
    status && status.last_read_at
  end

  # What was read just before an account was switched off doesn't count any more. `fun`
  # gives a list of differences, with a nil where there was none.
  defp transaction(account, source, fun) do
    {:ok, lines} =
      Repo.transaction(fn ->
        account = Inventory.get_account!(account.id, load: :region_statuses)
        if account.status == :on, do: fun.(account), else: []
      end)

    if source != :event do
      for line when line != nil <- lines, do: EventLog.record_difference(account, source, line)
    end

    :ok
  end

  # Events wait in the queue while an account is off. Counting from an old one would stop
  # an instance as soon as the account is on again.
  defp since_on(%DateTime{} = event_at, %{status_changed_at: %DateTime{} = on_at}),
    do: Enum.max([event_at, on_at], DateTime)

  defp since_on(event_at, _account), do: event_at

  defp known(account, region) do
    Map.new(Inventory.instances_in_region!(account.id, region), &{&1.external_id, &1})
  end

  defp save(account, info, known, read_at, event_at) do
    unless newer?(known, read_at) do
      %{account_id: account.id, info: info, last_seen_at: read_at}
      |> Inventory.observe_instance!()
      |> observed(known, read_at, event_at)
    end
  end

  defp gone(instance, read_at) do
    unless instance.observed_state == :gone or newer?(instance, read_at) do
      instance |> Inventory.mark_gone!(read_at) |> observed(instance, read_at, nil)
    end
  end

  defp observed(instance, known, read_at, event_at) do
    line = Differences.find(instance, known, read_at)
    Reconciler.observed(instance, known, read_at, event_at)
    line
  end

  defp newer?(nil, _read_at), do: false
  defp newer?(instance, read_at), do: DateTime.after?(instance.last_seen_at, read_at)
end
