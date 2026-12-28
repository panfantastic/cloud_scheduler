defmodule CloudScheduler.Inventory.Observer do
  @moduledoc """
  Saves what was read from a cloud.

  `read_at` is when the read began. An instance that has been read more recently
  is left alone, so a slow poll can't undo what an event has shown since.

  Each instance's run is brought in line in the same transaction.
  """

  alias CloudScheduler.{Clock, Inventory, Provider, Repo}
  alias CloudScheduler.Scheduling.Reconciler

  @doc "Reads one instance, which has its account loaded, from its cloud and saves it."
  def read(%{account: %{status: status}}) when status != :on,
    do: {:error, "The account is switched off."}

  def read(instance) do
    read_at = Clock.now()

    case Provider.get_instance(instance) do
      {:ok, info} ->
        instance_read(instance.account, info, read_at)

      {:error, :not_found} ->
        instance_missing(instance.account, instance.region, instance.external_id, read_at)

      error ->
        error
    end
  end

  @doc "Saves a whole region. Instances that weren't returned are gone."
  def region_read(account, region, infos, read_at) do
    transaction(account, fn account ->
      known = known(account, region)
      Enum.each(infos, &save(account, &1, known[&1.external_id], read_at, nil))

      returned = MapSet.new(infos, & &1.external_id)

      for {external_id, instance} <- known, external_id not in returned do
        gone(instance, read_at)
      end
    end)
  end

  @doc "Saves one instance. `event_at` is the time of the event that led to it, if one did."
  def instance_read(account, info, read_at, event_at \\ nil) do
    transaction(account, fn account ->
      known = known(account, info.region)[info.external_id]
      save(account, info, known, read_at, since_on(event_at, account))
    end)
  end

  @doc "The cloud says that this instance doesn't exist."
  def instance_missing(account, region, external_id, read_at) do
    transaction(account, fn account ->
      if instance = known(account, region)[external_id], do: gone(instance, read_at)
    end)
  end

  # What was read just before an account was switched off doesn't count any more.
  defp transaction(account, fun) do
    {:ok, _} =
      Repo.transaction(fn ->
        account = Inventory.get_account!(account.id)
        if account.status == :on, do: fun.(account)
      end)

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
      |> Reconciler.observed(known, read_at, event_at)
    end
  end

  defp gone(instance, read_at) do
    unless instance.observed_state == :gone or newer?(instance, read_at) do
      instance |> Inventory.mark_gone!() |> Reconciler.observed(instance, read_at, nil)
    end
  end

  defp newer?(nil, _read_at), do: false
  defp newer?(instance, read_at), do: DateTime.after?(instance.last_seen_at, read_at)
end
