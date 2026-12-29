defmodule CloudScheduler.Inventory.Grouping do
  @moduledoc """
  Arranges instances for the list: by account when there are several, then by the groups of
  a `CloudScheduler.Inventory.ListLayout`, and sorted within each group. SPEC.md, section 8.
  """

  alias CloudScheduler.Inventory.{ListField, PowerState}

  @doc """
  The groups in order, each with its whole path as one label, such as "prod, acme". The
  instances need their account loaded, and their open run to be sorted by anything but name.
  """
  @spec sections([map()], accounts :: non_neg_integer(), struct()) :: [{String.t(), [map()]}]
  def sections(instances, account_count, layout) do
    instances = sorted(instances, layout.sort)

    if account_count > 1 do
      instances
      |> Enum.group_by(& &1.account.id)
      |> Enum.map(fn {_id, [%{account: account} | _] = own} -> {account.name, own} end)
      |> Enum.sort_by(fn {name, _own} -> natural(name) end)
      |> Enum.flat_map(fn {name, own} -> by_tags(own, layout.groups, [name]) end)
    else
      by_tags(instances, layout.groups, [])
    end
  end

  @doc """
  Keeps rows where they were when only what they are sorted by has changed, so that none
  moves while someone looks at it. `before` is the sections that they were shown.
  """
  def hold(sections, before) do
    places =
      before
      |> Enum.flat_map(&elem(&1, 1))
      |> Enum.with_index()
      |> Map.new(fn {instance, place} -> {instance.id, place} end)

    # A row that wasn't there comes after the others, and those keep the order they have.
    for {label, own} <- sections,
        do: {label, Enum.sort_by(own, &Map.get(places, &1.id, map_size(places)))}
  end

  defp by_tags([], _groups, _path), do: []
  defp by_tags(instances, [], path), do: [{Enum.join(path, ", "), instances}]

  defp by_tags(instances, [{key, order} | groups], path) do
    {tagged, untagged} = Enum.split_with(instances, &(value(&1, key) != nil))

    if tagged == [] do
      by_tags(instances, groups, path)
    else
      tagged
      |> Enum.group_by(&String.downcase(value(&1, key)))
      |> Enum.sort_by(fn {value, _own} -> natural(value) end, order)
      |> Enum.map(fn {_value, own} -> {label(own, key), own} end)
      |> Enum.concat([{"No #{ListField.label(key)}", untagged}])
      |> Enum.flat_map(fn {label, own} -> by_tags(own, groups, path ++ [label]) end)
    end
  end

  # `Prod` and `prod` share a group, named after the commoner spelling.
  defp label(instances, key) do
    instances
    |> Enum.frequencies_by(&value(&1, key))
    |> Enum.max_by(fn {value, count} -> {count, value} end)
    |> elem(0)
  end

  # An empty tag says no more than a missing one.
  defp value(instance, key) do
    value = ListField.value(instance, key)
    if value != nil and String.trim(value) != "", do: String.trim(value)
  end

  defp sorted(instances, {:name, order}), do: Enum.sort_by(instances, &name/1, order)

  defp sorted(instances, {:state, order}),
    do: instances |> by_name() |> Enum.sort_by(&state/1, order)

  # Those without a stop time come last either way.
  defp sorted(instances, {:stop, order}) do
    {with_time, without} = instances |> by_name() |> Enum.split_with(&(stop_at(&1) != nil))
    Enum.sort_by(with_time, &stop_at/1, {order, DateTime}) ++ without
  end

  defp by_name(instances), do: Enum.sort_by(instances, &name/1)
  defp name(instance), do: {natural(instance.name || instance.external_id), instance.external_id}

  defp state(instance) do
    case PowerState.shown(instance) do
      :running -> 0
      :pending -> 1
      :stopping -> 2
      _off -> 3
    end
  end

  defp stop_at(%{open_run: %{stop_mode: :at, stop_at: stop_at}}), do: stop_at
  defp stop_at(_instance), do: nil

  @doc "What to sort a text by, so that web-2 comes before web-10, and case makes no difference."
  def natural(text) do
    ~r/\d+|\D+/u
    |> Regex.scan(text |> String.trim() |> String.downcase())
    |> Enum.map(fn [part] ->
      case Integer.parse(part) do
        {number, ""} -> {0, number}
        _text -> {1, part}
      end
    end)
  end
end
