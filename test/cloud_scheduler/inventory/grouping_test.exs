defmodule CloudScheduler.Inventory.GroupingTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Inventory, Scheduling, Tick}
  alias CloudScheduler.Inventory.{Grouping, ListLayout, Poller}

  defp grouped(accounts, layout \\ %ListLayout{}) do
    details = [open_run: [:power_actions]]

    for {label, own} <-
          Grouping.sections(Inventory.list_instances!(%{}, load: details), accounts, layout),
        do: {label, Enum.map(own, & &1.external_id)}
  end

  test "S25 grouping: by environment then client, then by client alone" do
    account()
    cloud_instance("i-acme", tags: %{"environment" => "prod", "client" => "acme"})
    cloud_instance("i-globex", tags: %{"environment" => "prod", "client" => "globex"})
    cloud_instance("i-bastion", tags: %{"environment" => "prod"})
    cloud_instance("i-upper", tags: %{"environment" => "Prod", "client" => "acme"})
    cloud_instance("i-dev", tags: %{"environment" => "dev"})
    cloud_instance("i-bare")
    Poller.poll_all()

    assert grouped(1) == [
             {"dev", ["i-dev"]},
             {"prod, acme", ["i-acme", "i-upper"]},
             {"prod, globex", ["i-globex"]},
             {"prod, No client", ["i-bastion"]},
             {"No environment", ["i-bare"]}
           ]

    # The other way round, and those without the tag still come last.
    assert grouped(1, %ListLayout{groups: [{"client", :desc}]}) == [
             {"globex", ["i-globex"]},
             {"acme", ["i-acme", "i-upper"]},
             {"No client", ["i-bare", "i-bastion", "i-dev"]}
           ]

    assert [{"", all}] = grouped(1, %ListLayout{groups: []})
    assert length(all) == 6
  end

  test "S25 grouping: several accounts are the top level" do
    account()
    account(name: "Lab", account_ref: "222222222222")
    cloud_instance("i-1", tags: %{"environment" => "dev"})
    cloud_instance("i-2", account_ref: "222222222222", tags: %{"client" => "x", "Client" => "y"})
    Poller.poll_all()
    assert grouped(2) == [{"Lab, x", ["i-2"]}, {"Main, dev", ["i-1"]}]
  end

  test "S70 the list's settings: sorted by name, with numbers as numbers" do
    account()

    for {id, name, tier} <- [
          {"i-1", "web-10", "10"},
          {"i-2", "Web-2", "9"},
          {"i-3", "db", "9"},
          {"i-4", "web-1", "10"}
        ],
        do: cloud_instance(id, tags: %{"Name" => name, "tier" => tier})

    Poller.poll_all()

    assert grouped(1, %ListLayout{groups: []}) == [{"", ["i-3", "i-4", "i-2", "i-1"]}]

    assert grouped(1, %ListLayout{groups: [{"tier", :asc}], sort: {:name, :desc}}) ==
             [{"9", ["i-2", "i-3"]}, {"10", ["i-1", "i-4"]}]
  end

  test "S70 the list's settings: sorted by state and by stop time, then by name" do
    account()
    at("15:00")
    for id <- ~w(i-a i-b i-c i-d i-e), do: cloud_instance(id)
    Tick.start()
    user = user()
    Scheduling.start_run!(seen("i-b").id, %{stop_mode: :indefinite}, actor: user)
    Scheduling.start_run!(seen("i-c").id, %{minutes: 120}, actor: user)
    Scheduling.start_run!(seen("i-e").id, %{minutes: 60}, actor: user)
    Tick.run()

    by = fn sort -> grouped(1, %ListLayout{groups: [], sort: sort}) |> hd() |> elem(1) end
    assert by.({:state, :asc}) == ~w(i-b i-c i-e i-a i-d)
    assert by.({:state, :desc}) == ~w(i-a i-d i-b i-c i-e)
    assert by.({:stop, :asc}) == ~w(i-e i-c i-a i-b i-d)
    assert by.({:stop, :desc}) == ~w(i-c i-e i-a i-b i-d)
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
    assert listed(%{tags: %{"team" => "(none)"}}) == ["i-2"]
    assert listed(%{search: "ops"}) == []
    assert listed(%{search: "OPS", search_tags: ["team"]}) == ["i-1"]
  end
end
