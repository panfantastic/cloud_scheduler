defmodule CloudScheduler.Inventory.Grouping do
  @moduledoc """
  Arranges instances for the list: by account when there are several, then by
  each account's `group_tag_keys` in turn. SPEC.md, section 8.
  """

  @type tree :: {:instances, [map()]} | {:groups, [{label :: String.t(), tree()}]}

  @doc "Groups instances that have their account loaded, keeping their order."
  @spec group([map()], accounts :: non_neg_integer()) :: tree()
  def group(instances, account_count) do
    by_account = Enum.group_by(instances, & &1.account.id)

    if account_count > 1 do
      {:groups,
       by_account
       |> Enum.map(fn {_id, [%{account: account} | _] = own} ->
         {account.name, by_tags(own, account.group_tag_keys)}
       end)
       |> Enum.sort_by(fn {name, _tree} -> String.downcase(name) end)}
    else
      case instances do
        [] -> {:instances, []}
        [%{account: account} | _] -> by_tags(instances, account.group_tag_keys)
      end
    end
  end

  defp by_tags(instances, []), do: {:instances, instances}

  defp by_tags(instances, [key | keys]) do
    {tagged, untagged} = Enum.split_with(instances, &(value(&1, key) != nil))

    if tagged == [] do
      by_tags(instances, keys)
    else
      groups =
        tagged
        |> Enum.group_by(&String.downcase(value(&1, key)))
        |> Enum.sort_by(fn {value, _instances} -> value end)
        |> Enum.map(fn {_value, own} -> {label(own, key), by_tags(own, keys)} end)

      rest = if untagged == [], do: [], else: [{"No #{key}", by_tags(untagged, keys)}]
      {:groups, groups ++ rest}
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
    case instance.tags[key] do
      value when value in [nil, ""] -> nil
      value -> value
    end
  end
end
