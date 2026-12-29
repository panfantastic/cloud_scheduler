defmodule CloudSchedulerWeb.ListFilters do
  @moduledoc """
  The search box and the filters above the instances list, which `ListLayout` decides. The
  list has them, and so has its preview in the settings.
  """
  use CloudSchedulerWeb, :html

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.{Grouping, ListField}
  alias CloudScheduler.Inventory.Instance.ListFilter
  alias CloudSchedulerWeb.Times

  @doc "What was picked, from the parameters of an address or a form."
  def read(params) do
    %{
      search: text(params["search"]),
      show_unmanaged: params["show_unmanaged"] == "true",
      tags: tags(params["tags"])
    }
  end

  defp text(value) when is_binary(value), do: value
  defp text(_value), do: ""

  defp tags(tags) when is_map(tags) do
    Map.filter(tags, fn {_key, value} -> is_binary(value) and value != "" end)
  end

  defp tags(_tags), do: %{}

  @doc "Without the tags that have no filter, so that nothing is hidden unseen."
  def only_offered(filters, layout), do: %{filters | tags: Map.take(filters.tags, layout.filters)}

  @doc """
  The instances to show, with their account and what else `load` names, and which of all
  those that the other filters let through were running or stopped.

  `power` is that from the time before, or empty to look afresh. With it, no row comes or
  goes because its instance has started or stopped while someone looks at the list.
  """
  def instances(filters, layout, load, power \\ %{}) do
    %{tags: tags} = filters = only_offered(filters, layout)
    {wanted, tags} = Map.pop(tags, ListField.state(), "")
    wanted = tidy(wanted)

    found =
      %{filters | tags: tags}
      |> Map.put(:search_tags, layout.search)
      |> Inventory.list_instances!(load: load)

    power = Map.merge(Map.new(found, &{&1.id, ListField.power(&1)}), power)
    {Enum.filter(found, &(wanted not in ["running", "stopped"] or power[&1.id] == wanted)), power}
  end

  attr :id, :string, required: true
  attr :layout, :map, required: true
  attr :filters, :map, required: true
  attr :instances, :list, required: true, doc: "all that the filters could show"
  attr :rest, :global, include: ~w(phx-change phx-submit phx-target)

  def list_filters(assigns) do
    ~H"""
    <form id={@id} class="flex flex-wrap items-end gap-4" {@rest}>
      <label class="flex flex-col gap-1">
        Search
        <input
          type="search"
          name="search"
          value={@filters.search}
          phx-debounce="200"
          placeholder={placeholder(@layout.search)}
          class="input"
        />
      </label>
      <div
        :for={{key, picked, values} <- choices(@layout, @instances, @filters.tags)}
        class="flex flex-col gap-1"
      >
        <label for={"#{@id}-#{key}"}>{Times.capitalize(ListField.label(key))}</label>
        <select id={"#{@id}-#{key}"} name={"tags[#{key}]"} class="select">
          <option value="">All</option>
          <option :for={{value, label} <- values} value={value} selected={value == picked}>
            {label}
          </option>
        </select>
      </div>
      <label class="flex items-center gap-2 h-11">
        <input
          type="checkbox"
          name="show_unmanaged"
          value="true"
          checked={@filters.show_unmanaged}
          class="toggle"
        /> Show unmanaged
      </label>
    </form>
    """
  end

  defp placeholder([]), do: "Name or ID"

  defp placeholder(keys),
    do:
      Enum.join(
        ["Name", "ID" | keys |> ListField.in_order() |> Enum.map(&ListField.label/1)],
        ", "
      )

  # The choices don't shrink as filters are picked, and a picked one stays on offer even
  # once nothing has it.
  defp choices(layout, instances, chosen) do
    for key <- ListField.in_order(layout.filters) do
      picked = chosen |> Map.get(key, "") |> tidy()
      {key, picked, values(key, picked, instances)}
    end
  end

  defp values(key, picked, instances) do
    if key == ListField.state() do
      [{"running", "Running"}, {"stopped", "Stopped"}]
    else
      found = Enum.map(instances, &tidy(ListField.value(&1, key)))
      none = ListFilter.none()

      values =
        [picked | found]
        |> Enum.reject(&(&1 in ["", none]))
        |> Enum.uniq()
        |> Enum.sort_by(&Grouping.natural/1)
        |> Enum.map(&{&1, &1})

      without =
        if picked == none or "" in found, do: [{none, "No #{ListField.label(key)}"}], else: []

      values ++ without
    end
  end

  defp tidy(nil), do: ""
  defp tidy(value), do: value |> String.trim() |> String.downcase()
end
