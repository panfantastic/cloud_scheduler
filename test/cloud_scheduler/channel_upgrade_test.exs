defmodule CloudScheduler.ChannelUpgradeTest do
  @moduledoc "An upgrade from a version in which an account had a default channel."
  use ExUnit.Case, async: false

  alias CloudScheduler.Repo

  @before 20_261_230_104_525

  @tag :tmp_dir
  @tag :capture_log
  test "S92 the channels: each account keeps the channel that it had", %{tmp_dir: dir} do
    {:ok, repo} =
      Repo.start_link(
        name: nil,
        database: Path.join(dir, "old.db"),
        pool: DBConnection.ConnectionPool,
        pool_size: 1
      )

    old = Repo.put_dynamic_repo(repo)
    on_exit(fn -> Repo.put_dynamic_repo(old) end)
    migrate = &Ecto.Migrator.run(Repo, :up, [log: false, dynamic_repo: repo] ++ &1)
    migrate.(to: @before)

    for {ref, channel} <- [
          {"1", "ops"},
          {"2", " #prod"},
          {"3", nil},
          {"4", "C0123ABCD"},
          {"5", "#"}
        ] do
      Repo.query!(
        "INSERT INTO cloud_accounts (id, name, provider, account_ref, role_arn, regions, default_slack_channel) " <>
          "VALUES (?, 'X', 'aws', ?, 'x', '[]', ?)",
        [ref, ref, channel]
      )
    end

    migrate.(all: true)

    assert Repo.query!(
             "SELECT specific_slack_channel, override_default_channel FROM cloud_accounts ORDER BY id"
           ).rows == [["ops", 0], ["prod", 0], [nil, 0], ["C0123ABCD", 0], [nil, 0]]
  end
end
