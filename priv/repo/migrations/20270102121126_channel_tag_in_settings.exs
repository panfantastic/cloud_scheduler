defmodule CloudScheduler.Repo.Migrations.ChannelTagInSettings do
  @moduledoc """
  One key for the tag that names a Slack channel, in place of each account's own. If the
  accounts that had one all had the same, it becomes the setting. If not, nothing is chosen:
  the change keeps what they had, and the app asks an admin to choose.
  """

  use Ecto.Migration

  def up do
    execute(&carry_over/0)

    alter table(:cloud_accounts) do
      remove :slack_tag_key
    end
  end

  defp carry_over do
    %{rows: rows} =
      repo().query!(
        "SELECT name, slack_tag_key FROM cloud_accounts WHERE status != 'removed' ORDER BY name, id"
      )

    had = for [name, key] <- rows, key = String.trim(key || ""), key != "", do: {name, key}

    case had |> Enum.map(&elem(&1, 1)) |> Enum.uniq() do
      [] -> :ok
      [key] -> save("", key)
      _differ -> save(Enum.map_join(had, ", ", fn {name, key} -> "#{key} (#{name})" end), "")
    end
  end

  defp save(old_value, value) do
    repo().query!(
      "INSERT INTO setting_changes (name, old_value, value, changed_at) VALUES ('channel_tag_key', ?, ?, ?)",
      [old_value, value, DateTime.to_iso8601(DateTime.utc_now())]
    )
  end

  def down do
    alter table(:cloud_accounts) do
      add :slack_tag_key, :text
    end

    execute """
    UPDATE cloud_accounts SET slack_tag_key = (
      SELECT NULLIF(value, '') FROM setting_changes
      WHERE name = 'channel_tag_key' ORDER BY id DESC LIMIT 1
    )
    """

    execute "DELETE FROM setting_changes WHERE name = 'channel_tag_key'"
  end
end
