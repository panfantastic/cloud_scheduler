defmodule CloudScheduler.Repo.Migrations.ListLayout do
  @moduledoc """
  One arrangement of the instances list for everyone, in place of each account's
  `group_tag_keys`. The first account that had a grouping of its own decides the groups,
  and every tag that some account was grouped by keeps its filter.
  """

  use Ecto.Migration

  @default ["environment", "client"]

  def up do
    # SQLite can't change a column, so the table is made again. Nothing refers to it.
    execute """
    CREATE TABLE "setting_changes_new" (
      "changed_by_id" TEXT CONSTRAINT "setting_changes_changed_by_id_fkey" REFERENCES "users"("id"),
      "changed_at" TEXT NOT NULL,
      "value" TEXT NOT NULL,
      "old_value" TEXT NOT NULL,
      "name" TEXT NOT NULL,
      "id" INTEGER NOT NULL PRIMARY KEY AUTOINCREMENT
    )
    """

    execute """
    INSERT INTO setting_changes_new (id, name, old_value, value, changed_at, changed_by_id)
    SELECT id, name, old_value, value, changed_at, changed_by_id FROM setting_changes ORDER BY id
    """

    execute "DROP TABLE setting_changes"
    execute "ALTER TABLE setting_changes_new RENAME TO setting_changes"
    execute(&carry_over/0)

    alter table(:cloud_accounts) do
      remove :group_tag_keys
    end
  end

  defp carry_over do
    %{rows: rows} =
      repo().query!(
        "SELECT group_tag_keys FROM cloud_accounts WHERE status != 'removed' ORDER BY status = 'on' DESC, name"
      )

    accounts =
      for [text] <- rows, do: text |> Jason.decode!() |> Enum.reject(&(&1 == "")) |> Enum.uniq()

    groups = Enum.find(accounts, @default, &(&1 != @default))
    filters = if accounts == [], do: @default, else: accounts |> Enum.concat() |> Enum.uniq()
    value = layout(groups, filters)

    if value != layout(@default, @default) do
      repo().query!(
        "INSERT INTO setting_changes (name, old_value, value, changed_at) VALUES ('list_layout', ?, ?, ?)",
        [layout(@default, @default), value, DateTime.to_iso8601(DateTime.utc_now())]
      )
    end
  end

  # As CloudScheduler.Inventory.ListLayout.encode/1 was when this was written.
  defp layout(groups, filters) do
    Jason.encode!(%{
      groups: for(tag <- Enum.take(groups, 3), do: [tag, "asc"]),
      sort: ["name", "asc"],
      search: [],
      filters: Enum.sort_by(filters, &{String.starts_with?(&1, "aws:"), String.downcase(&1), &1})
    })
  end

  def down do
    alter table(:cloud_accounts) do
      add :group_tag_keys, {:array, :text}, null: false, default: ~s(["environment","client"])
    end

    # The older app needs someone for each change.
    execute "DELETE FROM setting_changes WHERE changed_by_id IS NULL OR name = 'list_layout'"
  end
end
