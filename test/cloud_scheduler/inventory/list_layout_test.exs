defmodule CloudScheduler.Inventory.ListLayoutTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Configuration, Settings}
  alias CloudScheduler.Inventory.{Grouping, ListField, ListLayout}

  setup do
    put_setting(:list_layout, nil)
    put_setting(:account_admin_emails, ["sam@example.com"])
    :ok
  end

  defp groups(layout), do: Enum.map(layout.groups, &elem(&1, 0))

  test "S70 the list's settings: a tag taken from another group swaps the two" do
    layout = %ListLayout{groups: [{"a", :desc}, {"b", :asc}]}
    assert ListLayout.put_group(layout, 0, "b").groups == [{"b", :asc}, {"a", :desc}]
    assert groups(ListLayout.put_group(layout, 1, "c")) == ~w(a c)
    assert groups(ListLayout.put_group(layout, 2, "c")) == ~w(a b c)
    assert groups(ListLayout.put_group(layout, 2, "a")) == ~w(b a)
    # Without a tag, those after it move up.
    assert groups(ListLayout.put_group(layout, 0, "")) == ~w(b)
    # Out of reach
    assert ListLayout.put_group(layout, 3, "c") == layout
    assert ListLayout.put_group(layout, 2, "") == layout
  end

  test "S75 more groups: up to ten" do
    ten = for n <- 1..10, do: {"tag#{n}", :asc}

    layout =
      Enum.reduce(0..9, %ListLayout{groups: []}, &ListLayout.put_group(&2, &1, "tag#{&1 + 1}"))

    assert layout.groups == ten
    assert ListLayout.put_group(layout, 10, "one more") == layout
    assert {:ok, ^layout} = layout |> ListLayout.encode() |> ListLayout.decode()

    assert %{layout | groups: ten ++ [{"b", :asc}]} |> ListLayout.encode() |> ListLayout.decode() ==
             :error
  end

  test "S70 the list's settings: the tags to choose from" do
    instances = [
      %{tags: %{"Name" => "x", "owner" => "a", "aws:stack" => "b"}},
      %{tags: %{"Owner" => "a", "client" => ""}}
    ]

    assert ListLayout.offered(instances, [%ListLayout{search: ["gone"], filters: [], groups: []}]) ==
             ["client", "gone", "Owner", "owner", "aws:stack"]
  end

  test "S70 the list's settings: in words" do
    assert ListLayout.describe(%ListLayout{}) == [
             "Grouped by environment, then client.",
             "Sorted by name, A to Z.",
             "Search looks in name and ID.",
             "Filters: client and environment."
           ]

    assert ListLayout.describe(%ListLayout{
             groups: [],
             sort: {:state, :asc},
             search: ["owner"],
             filters: []
           }) == [
             "Not grouped.",
             "Sorted by running or stopped, running first.",
             "Search looks in name, ID and owner.",
             "No filters."
           ]
  end

  @region "aws:detail:region"
  @type_ "aws:detail:instance_type"
  @state "aws:detail:state"

  test "S72 AWS details: a tag with the same name isn't mistaken for one" do
    instance = %{region: "eu-west-1", instance_type: "t3.micro", tags: %{"region" => "north"}}
    assert ListField.value(instance, "region") == "north"
    assert ListField.value(instance, @region) == "eu-west-1"
    assert ListField.value(instance, @type_) == "t3.micro"

    layout = %ListLayout{
      groups: [{@region, :asc}, {"region", :desc}],
      search: ["owner", @type_],
      filters: ["region", @state, @region]
    }

    assert ListLayout.describe(layout) == [
             "Grouped by region, then region (tag) (Z to A).",
             "Sorted by name, A to Z.",
             "Search looks in name, ID, instance type and owner.",
             "Filters: region, running or stopped and region (tag)."
           ]

    assert {:ok, same} = layout |> ListLayout.encode() |> ListLayout.decode()
    assert same.groups == layout.groups
    # They have a place of their own, apart from the tags.
    assert ListLayout.offered([instance], [layout]) == ["owner", "region"]
  end

  test "S72 AWS details: groups by region and type, and one without a type comes last" do
    machine = fn id, region, type ->
      %{id: id, external_id: id, name: id, tags: %{}, region: region, instance_type: type}
    end

    instances = [
      machine.("a", "us-east-1", "t3.micro"),
      machine.("b", "eu-west-1", nil),
      machine.("c", "eu-west-1", "m5.large")
    ]

    layout = %ListLayout{groups: [{@region, :asc}, {@type_, :asc}]}

    assert for({label, own} <- Grouping.sections(instances, 1, layout), do: {label, ids(own)}) ==
             [
               {"eu-west-1, m5.large", ["c"]},
               {"eu-west-1, No instance type", ["b"]},
               {"us-east-1, t3.micro", ["a"]}
             ]
  end

  test "S72 AWS details: one that is starting or stopping isn't off yet" do
    power = &ListField.power(%{open_run: nil, observed_state: &1})
    assert Enum.map([:pending, :running, :stopping], power) |> Enum.uniq() == ["running"]
    assert power.(:stopped) == "stopped"
  end

  defp ids(instances), do: Enum.map(instances, & &1.id)

  test "S70 the list's settings: saved, and there after a restart" do
    layout = %ListLayout{groups: [{"team", :desc}], sort: {:stop, :asc}, search: ["b", "a"]}
    assert :ok = Configuration.change_list(layout, user())
    Application.put_env(:cloud_scheduler, :list_layout, nil)
    :ok = Configuration.load()
    assert Settings.list_layout() == %{layout | search: ["a", "b"]}

    # The same again is no change.
    assert :ok = Configuration.change_list(layout, user())
    assert [%{name: :list_layout, changed_by: %{email: _}}] = Configuration.history()

    for text <- ["", "[]", "{}", ~s({"groups":[],"sort":["name","up"],"search":[],"filters":[]})],
        do: assert(ListLayout.decode(text) == :error)
  end

  test "S70 the list's settings: nobody replaces what they haven't seen" do
    old = Settings.list_layout()
    kims = %ListLayout{groups: []}
    :ok = Configuration.change_list(kims, user())
    mine = %ListLayout{groups: [{"team", :asc}]}
    assert {:error, :changed} = Configuration.change_list(mine, user(), old)
    assert Settings.list_layout() == kims
    assert :ok = Configuration.change_list(mine, user(), kims)
    assert Settings.list_layout() == mine
  end

  test "S70 the list's settings: only an admin can save them" do
    layout = %ListLayout{groups: []}
    assert {:error, :forbidden} = Configuration.change_list(layout, user("ann@example.com"))
    assert {:error, :forbidden} = Configuration.change_list(layout, nil)
    assert Settings.list_layout() == %ListLayout{}
  end
end
