defmodule CloudScheduler.Inventory.GroupingTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.{Grouping, Poller}

  defp shape({:instances, instances}), do: Enum.map(instances, & &1.external_id)

  defp shape({:groups, groups}),
    do: Enum.map(groups, fn {label, tree} -> {label, shape(tree)} end)

  defp grouped(accounts), do: Inventory.list_instances!() |> Grouping.group(accounts) |> shape()

  test "S25 grouping: by environment then client, then by client alone" do
    account = account()
    cloud_instance("i-acme", tags: %{"environment" => "prod", "client" => "acme"})
    cloud_instance("i-globex", tags: %{"environment" => "prod", "client" => "globex"})
    cloud_instance("i-bastion", tags: %{"environment" => "prod"})
    cloud_instance("i-upper", tags: %{"environment" => "Prod", "client" => "acme"})
    cloud_instance("i-dev", tags: %{"environment" => "dev"})
    cloud_instance("i-bare")
    Poller.poll_all()

    assert grouped(1) == [
             {"dev", ["i-dev"]},
             {"prod",
              [
                {"acme", ["i-acme", "i-upper"]},
                {"globex", ["i-globex"]},
                {"No client", ["i-bastion"]}
              ]},
             {"No environment", ["i-bare"]}
           ]

    Inventory.update_account!(account, %{group_tag_keys: ["client"]})

    assert grouped(1) == [
             {"acme", ["i-acme", "i-upper"]},
             {"globex", ["i-globex"]},
             {"No client", ["i-bare", "i-bastion", "i-dev"]}
           ]

    Inventory.update_account!(account, %{group_tag_keys: []})
    assert length(grouped(1)) == 6 and "i-dev" in grouped(1)
  end

  test "several accounts are the top level, each with its own tag keys" do
    account(group_tag_keys: ["environment"])
    account(name: "Lab", account_ref: "222222222222", group_tag_keys: ["Team"])
    cloud_instance("i-1", tags: %{"environment" => "dev"})
    cloud_instance("i-2", account_ref: "222222222222", tags: %{"Team" => "ops", "team" => "x"})
    Poller.poll_all()

    assert grouped(2) == [{"Lab", [{"ops", ["i-2"]}]}, {"Main", [{"dev", ["i-1"]}]}]
  end

  test "the list can be searched and filtered on any tag, ignoring case" do
    account()
    cloud_instance("i-1", tags: %{"Name" => "Web-1", "environment" => "Prod", "team" => "ops"})
    cloud_instance("i-2", tags: %{"environment" => "dev"})
    Poller.poll_all()

    assert listed(%{search: "web"}) == ["i-1"]
    assert listed(%{search: " I-2 "}) == ["i-2"]
    assert listed(%{tags: %{"environment" => "prod"}}) == ["i-1"]
    assert listed(%{tags: %{"environment" => "prod", "team" => "dev"}}) == []
    assert listed(%{tags: %{"environment" => ""}}) == ["i-2", "i-1"]
  end
end
