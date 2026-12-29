defmodule CloudScheduler.Inventory.ListField do
  @moduledoc """
  What the instances list can be grouped, searched and filtered by: any tag, and a few
  details that AWS gives about an instance.

  Each has a key. That of a tag is the tag's own. That of a detail begins with `aws:`,
  which AWS lets nobody use for a tag, so the two are never mixed up.
  """

  alias CloudScheduler.Inventory.PowerState

  @state "aws:detail:state"

  # In the order that they are shown.
  @details [
    {"aws:detail:region", "region", [:group, :search, :filter]},
    {"aws:detail:instance_type", "instance type", [:group, :search, :filter]},
    {@state, "running or stopped", [:filter]}
  ]
  @labels Map.new(@details, fn {key, label, _uses} -> {key, label} end)
  @places @details |> Enum.with_index() |> Map.new(fn {{key, _, _}, at} -> {key, at} end)

  @doc "The details, each with its label and what it can be used for."
  def details, do: @details

  @doc "The keys of the details that can be used for `:group`, `:search` or `:filter`."
  def details_for(use), do: for({key, _label, uses} <- @details, use in uses, do: key)

  def detail?(key), do: is_map_key(@labels, key)

  @doc "The key of being running or stopped, which only filters."
  def state, do: @state

  @doc "What to call it. A tag that is called the same as a detail says that it is a tag."
  def label(key) do
    cond do
      detail?(key) -> @labels[key]
      String.downcase(key) in Map.values(@labels) -> "#{key} (tag)"
      true -> key
    end
  end

  @doc "The instance's value, or nil."
  def value(instance, "aws:detail:region"), do: instance.region
  def value(instance, "aws:detail:instance_type"), do: instance.instance_type
  def value(instance, key), do: instance.tags[key]

  @doc """
  "running" or "stopped", of an instance with its open run and power actions loaded. One
  that is starting or stopping is still running, because it isn't off.
  """
  def power(instance) do
    if PowerState.shown(instance) in [:pending, :running, :stopping],
      do: "running",
      else: "stopped"
  end

  @doc "The details first, then the tags from A to Z, with those that AWS adds itself last."
  def in_order(keys) do
    Enum.sort_by(keys, fn key ->
      kind =
        cond do
          detail?(key) -> 0
          String.starts_with?(key, "aws:") -> 2
          true -> 1
        end

      {kind, @places[key] || 0, String.downcase(key), key}
    end)
  end
end
