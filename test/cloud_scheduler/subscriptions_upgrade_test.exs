defmodule CloudScheduler.SubscriptionsUpgradeTest do
  @moduledoc "An upgrade from a version in which only the holder of a lock got direct messages."
  use ExUnit.Case, async: false

  alias CloudScheduler.Repo

  @before 20_270_102_120_000
  @at "2026-01-05T10:00:00.000000Z"

  # The run's status, and who was told, who was still to be told after the stop, why not, and
  # who holds the lock. Then what is known of each person, as told, error and late_as.
  @runs [
    {"running", "sam", nil, nil, "sam", [{"sam", true, nil, nil}]},
    {"running", nil, nil, "down", "sam", [{"sam", false, "down", nil}]},
    # Someone else holds the lock by now.
    {"running", "priya", nil, "down", "sam",
     [{"priya", true, nil, nil}, {"sam", false, "down", nil}]},
    {"running", nil, nil, nil, "sam", []},
    {"running", nil, nil, "down", nil, []},
    {"stopping", nil, "sam", nil, nil, [{"sam", false, nil, "holder"}]},
    {"ended", "sam", "sam", nil, nil, [{"sam", true, nil, "holder"}]},
    {"ended", "sam", nil, nil, nil, []}
  ]

  setup %{tmp_dir: dir} do
    {:ok, repo} =
      Repo.start_link(
        name: nil,
        database: Path.join(dir, "old.db"),
        pool: DBConnection.ConnectionPool,
        pool_size: 1
      )

    old = Repo.put_dynamic_repo(repo)
    on_exit(fn -> Repo.put_dynamic_repo(old) end)
    {:ok, migrate: &Ecto.Migrator.run(Repo, &1, [log: false, dynamic_repo: repo] ++ &2)}
  end

  @tag :tmp_dir
  @tag :capture_log
  test "S99 after an upgrade: nobody is told twice, and nobody is forgotten", %{migrate: migrate} do
    migrate.(:up, to: @before)

    insert("cloud_accounts", %{
      id: "a",
      name: "Main",
      provider: "aws",
      account_ref: "a",
      role_arn: "x",
      regions: "[]",
      status: "on"
    })

    for who <- ["sam", "priya"],
        do: insert("users", %{id: who, email: who <> "@example.com", last_seen_at: @at})

    for {{status, told, late, error, holder, _expected}, n} <- Enum.with_index(@runs, 1) do
      insert("instances", %{
        id: "i#{n}",
        external_id: "i-#{n}",
        account_id: "a",
        region: "eu-west-1",
        observed_state: "running",
        tags: "{}",
        controllable: true,
        managed: true,
        last_seen_at: @at,
        unlock_on_stop: true,
        locked_by_id: holder
      })

      insert("runs", %{
        id: n,
        instance_id: "i#{n}",
        origin: "manual",
        status: status,
        started_at: @at,
        stop_mode: "at",
        stop_at: @at,
        told_holder_id: told,
        late_holder_id: late,
        dm_error: error
      })
    end

    before = old_runs()
    migrate.(:up, all: true)

    found =
      Repo.query!("SELECT run_id, user_id, told_at, error, late_as FROM personal_alerts").rows
      |> Enum.group_by(&hd/1, fn [_, who, at, error, late] -> {who, at != nil, error, late} end)

    for {{_, _, _, _, _, expected}, n} <- Enum.with_index(@runs, 1) do
      assert Enum.sort(Map.get(found, n, [])) == expected
    end

    assert Repo.query!("SELECT count(*) FROM subscriptions").rows == [[0]]
    assert Repo.query!("PRAGMA integrity_check").rows == [["ok"]]
    assert Repo.query!("PRAGMA foreign_key_check").rows == []

    # And back. The older app only knows of the holder of a lock, or of a late one.
    migrate.(:down, to_exclusive: @before)

    for {[id, told, late], [id, told_now, late_now]} <- Enum.zip(before, old_runs()) do
      assert late_now == late
      assert told_now == told or id in [3, 8]
    end
  end

  defp old_runs,
    do: Repo.query!("SELECT id, told_holder_id, late_holder_id FROM runs ORDER BY id").rows

  defp insert(table, row) do
    {columns, values} = Enum.unzip(row)
    marks = Enum.map_join(columns, ", ", fn _ -> "?" end)
    Repo.query!("INSERT INTO #{table} (#{Enum.join(columns, ", ")}) VALUES (#{marks})", values)
  end
end
