defmodule CloudScheduler.ChannelTagUpgradeTest do
  @moduledoc "An upgrade from a version in which each account named its own tag for a channel."
  use ExUnit.Case, async: false

  alias CloudScheduler.{Configuration, Repo, Settings}

  @before 20_270_101_164_056

  for {title, accounts, expected} <- [
        {"no account had one", [{"Main", nil, "on"}, {"Second", " ", "on"}], []},
        {"those that had one had the same",
         [{"Main", "slack", "on"}, {"Second", " slack ", "off"}, {"Third", nil, "on"}],
         [["", "slack", nil]]},
        {"they differ", [{"Second", "channel", "on"}, {"Main", "slack", "on"}],
         [["slack (Main), channel (Second)", "", nil]]},
        {"a removed account doesn't count", [{"Main", "slack", "on"}, {"Gone", "old", "removed"}],
         [["", "slack", nil]]}
      ] do
    @tag :tmp_dir
    @tag :capture_log
    test "S97 the tag for a channel, after an upgrade: #{title}", %{tmp_dir: dir} do
      {:ok, repo} =
        Repo.start_link(
          name: nil,
          database: Path.join(dir, "old.db"),
          pool: DBConnection.ConnectionPool,
          pool_size: 1
        )

      old = Repo.put_dynamic_repo(repo)
      key = Application.fetch_env!(:cloud_scheduler, :channel_tag_key)

      on_exit(fn ->
        Repo.put_dynamic_repo(old)
        Application.put_env(:cloud_scheduler, :channel_tag_key, key)
      end)

      migrate = &Ecto.Migrator.run(Repo, &1, [log: false, dynamic_repo: repo] ++ &2)
      migrate.(:up, to: @before)

      for {name, tag, status} <- unquote(Macro.escape(accounts)) do
        Repo.query!(
          "INSERT INTO cloud_accounts (id, name, provider, account_ref, role_arn, regions, slack_tag_key, status) " <>
            "VALUES (?, ?, 'aws', ?, 'x', '[]', ?, ?)",
          [name, name, name, tag, status]
        )
      end

      migrate.(:up, all: true)
      sql = "SELECT old_value, value, changed_by_id FROM setting_changes"
      assert Repo.query!(sql).rows == unquote(expected)

      :ok = Configuration.load()

      {kept, mixed} =
        case unquote(expected) do
          [] -> {nil, nil}
          [[_, "", _]] -> {nil, "slack (Main), channel (Second)"}
          [[_, key, _]] -> {key, nil}
        end

      assert Settings.channel_tag_key() == kept
      assert Configuration.mixed_channel_tags() == mixed

      # And back.
      migrate.(:down, to_exclusive: @before)
      assert Repo.query!(sql).rows == []

      assert Repo.query!("SELECT DISTINCT slack_tag_key FROM cloud_accounts").rows == [[kept]]
    end
  end
end
