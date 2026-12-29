defmodule CloudScheduler.Inventory.ListLayoutTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Configuration, Settings}
  alias CloudScheduler.Inventory.ListLayout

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
    three = ListLayout.put_group(layout, 2, "c")
    assert ListLayout.put_group(three, 3, "d") == three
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
