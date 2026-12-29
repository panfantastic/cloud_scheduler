defmodule CloudScheduler.Inventory.ListLayout do
  @moduledoc """
  How the instances list is arranged for everyone: what it is grouped by, how each group
  is sorted, and what can be searched and filtered. SPEC.md, section 8. Groups, search
  and filters are keys of `CloudScheduler.Inventory.ListField`: tags and AWS details.

  `CloudScheduler.Configuration` saves it, as the text that `encode/1` makes.
  """

  import CloudScheduler.Inventory.ListField, only: [detail?: 1, in_order: 1, label: 1]

  defstruct groups: [{"environment", :asc}, {"client", :asc}],
            sort: {:name, :asc},
            search: [],
            filters: ["client", "environment"]

  @type order :: :asc | :desc
  @type t :: %__MODULE__{
          groups: [{tag :: String.t(), order()}],
          sort: {:name | :state | :stop, order()},
          search: [String.t()],
          filters: [String.t()]
        }

  @most_groups 10
  @orders %{"asc" => :asc, "desc" => :desc}
  @sorts %{"name" => :name, "state" => :state, "stop" => :stop}

  def most_groups, do: @most_groups

  @doc "The words for each thing to sort by, with those for its two orders."
  def sorts do
    [
      name: {"Name", [asc: "A to Z", desc: "Z to A"]},
      state: {"Running or stopped", [asc: "Running first", desc: "Stopped first"]},
      stop: {"Stop time", [asc: "Soonest first", desc: "Latest first"]}
    ]
  end

  @doc """
  Gives a group a tag, or none when that is empty. A tag that another group has changes
  places with this one's, and without a tag the groups after it move up.
  """
  def put_group(%{groups: groups} = layout, at, _tag) when at not in 0..length(groups)//1,
    do: layout

  def put_group(%{groups: groups} = layout, at, ""),
    do: %{layout | groups: List.delete_at(groups, at)}

  def put_group(%{groups: groups} = layout, at, tag) do
    had = Enum.find_index(groups, &(elem(&1, 0) == tag))
    now = Enum.at(groups, at)

    groups =
      cond do
        had && now ->
          groups |> List.replace_at(at, Enum.at(groups, had)) |> List.replace_at(had, now)

        had ->
          List.delete_at(groups, had) ++ [Enum.at(groups, had)]

        now ->
          List.replace_at(groups, at, {tag, elem(now, 1)})

        length(groups) < @most_groups ->
          groups ++ [{tag, :asc}]

        true ->
          groups
      end

    %{layout | groups: groups}
  end

  def put_group_order(%{groups: groups} = layout, at, order) do
    case {Enum.at(groups, at), @orders[order]} do
      {{tag, _old}, new} when new != nil ->
        %{layout | groups: List.replace_at(groups, at, {tag, new})}

      _neither ->
        layout
    end
  end

  # Another thing to sort by has other words for its orders, so it begins with the first.
  def put_sort(layout, sort) do
    case @sorts[sort] do
      nil -> layout
      sort -> %{layout | sort: {sort, :asc}}
    end
  end

  def put_sort_order(%{sort: {sort, old}} = layout, order),
    do: %{layout | sort: {sort, @orders[order] || old}}

  @doc "The tags to choose from: all that the instances have, and all that are in use here."
  def offered(instances, layouts) do
    keys = Enum.flat_map(instances, &Map.keys(&1.tags))

    used =
      Enum.flat_map(
        layouts,
        &(Enum.map(&1.groups, fn {tag, _} -> tag end) ++ &1.search ++ &1.filters)
      )

    (Enum.reject(keys, &(&1 == "Name")) ++ Enum.reject(used, &detail?/1))
    |> Enum.uniq()
    |> in_order()
  end

  def encode(layout) do
    {sort, order} = layout.sort

    Jason.encode!(%{
      groups: Enum.map(layout.groups, &Tuple.to_list/1),
      sort: [sort, order],
      search: in_order(layout.search),
      filters: in_order(layout.filters)
    })
  end

  @spec decode(String.t()) :: {:ok, t()} | :error
  def decode(text) do
    with {:ok,
          %{"groups" => groups, "sort" => [sort, order], "search" => search, "filters" => filters}} <-
           Jason.decode(text),
         %{^sort => sort} <- @sorts,
         %{^order => order} <- @orders,
         true <- is_list(groups) and length(groups) <= @most_groups,
         true <-
           Enum.all?(groups, &match?([tag, o] when is_binary(tag) and o in ["asc", "desc"], &1)),
         true <-
           Enum.all?(
             [search, filters],
             &(is_list(&1) and Enum.all?(&1, fn tag -> is_binary(tag) end))
           ) do
      groups = for [tag, order] <- groups, do: {tag, @orders[order]}
      {:ok, %__MODULE__{groups: groups, sort: {sort, order}, search: search, filters: filters}}
    else
      _ -> :error
    end
  end

  @doc "The arrangement in words, one sentence for each part."
  def describe(layout) do
    [
      grouped(layout.groups),
      sorted(layout.sort),
      searched(layout.search),
      filtered(layout.filters)
    ]
  end

  defp grouped([]), do: "Not grouped."

  defp grouped(groups) do
    words = fn
      {key, :asc} -> label(key)
      {key, :desc} -> "#{label(key)} (Z to A)"
    end

    "Grouped by #{Enum.map_join(groups, ", then ", words)}."
  end

  defp sorted({sort, order}) do
    {what, orders} = Keyword.fetch!(sorts(), sort)
    order = orders[order]
    order = if sort == :name, do: order, else: String.downcase(order)
    "Sorted by #{String.downcase(what)}, #{order}."
  end

  defp searched(keys), do: "Search looks in #{listed(["name", "ID"] ++ labels(keys))}."
  defp filtered([]), do: "No filters."
  defp filtered([key]), do: "Filter: #{label(key)}."
  defp filtered(keys), do: "Filters: #{listed(labels(keys))}."

  defp labels(keys), do: keys |> in_order() |> Enum.map(&label/1)

  defp listed([one]), do: one

  defp listed(several) do
    {rest, [last]} = Enum.split(several, -1)
    "#{Enum.join(rest, ", ")} and #{last}"
  end
end
