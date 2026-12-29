defmodule CloudSchedulerWeb.ListFilters do
  @moduledoc """
  The search box and the filters above the instances list, which `ListLayout` decides. The
  list has them, and so has its preview in the settings.
  """
  use CloudSchedulerWeb, :html

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.{Grouping, ListLayout}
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

  @doc "The instances to show, with their account and what else `load` names."
  def instances(filters, layout, load) do
    filters
    |> only_offered(layout)
    |> Map.put(:search_tags, layout.search)
    |> Inventory.list_instances!(load: load)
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
        <label for={"#{@id}-#{key}"}>{Times.capitalize(key)}</label>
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
  defp placeholder(tags), do: Enum.join(["Name", "ID" | ListLayout.in_order(tags)], ", ")

  # The choices don't shrink as filters are picked, and a picked one stays on offer even
  # once nothing has it.
  defp choices(layout, instances, chosen) do
    for key <- ListLayout.in_order(layout.filters) do
      picked = chosen |> Map.get(key, "") |> tidy()
      found = Enum.map(instances, &tidy(&1.tags[key]))
      none = ListFilter.none()

      values =
        [picked | found]
        |> Enum.reject(&(&1 in ["", none]))
        |> Enum.uniq()
        |> Enum.sort_by(&Grouping.natural/1)
        |> Enum.map(&{&1, &1})

      without = if picked == none or "" in found, do: [{none, "No #{key}"}], else: []
      {key, picked, values ++ without}
    end
  end

  defp tidy(nil), do: ""
  defp tidy(value), do: value |> String.trim() |> String.downcase()
end
