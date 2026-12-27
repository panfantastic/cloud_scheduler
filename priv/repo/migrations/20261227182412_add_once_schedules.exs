defmodule CloudScheduler.Repo.Migrations.AddOnceSchedules do
  @moduledoc """
  A schedule has either `cron` or `start_at`, so `cron` can be empty.

  SQLite can't change that in place, so this makes the table again, as
  https://www.sqlite.org/lang_altertable.html describes in section 7. Foreign keys
  are off meanwhile, or dropping the old table would empty `runs.schedule_id`.
  """

  use Ecto.Migration

  # That setting does nothing inside a transaction, so this starts its own.
  @disable_ddl_transaction true

  @columns "id, instance_id, last_edited_by_id, last_fired_for, run_minutes, timezone, cron"

  def up, do: execute(&make_again/0)

  def down do
    raise "A schedule that starts once has no place in the old table. Restore a backup instead."
  end

  # All on one connection, because the setting belongs to it.
  defp make_again do
    repo().checkout(fn ->
      repo().query!("PRAGMA foreign_keys = OFF")

      try do
        {:ok, _} = repo().transaction(fn -> Enum.each(steps(), &repo().query!/1) end)
      after
        repo().query!("PRAGMA foreign_keys = ON")
      end
    end)
  end

  defp steps do
    [
      """
      CREATE TABLE "new_schedules" (
        "last_edited_by_id" TEXT CONSTRAINT "schedules_last_edited_by_id_fkey"
          REFERENCES "users"("id"),
        "instance_id" TEXT NOT NULL CONSTRAINT "schedules_instance_id_fkey"
          REFERENCES "instances"("id") ON DELETE CASCADE,
        "last_fired_for" TEXT NOT NULL,
        "run_minutes" INTEGER NOT NULL,
        "timezone" TEXT NOT NULL,
        "start_at" TEXT,
        "cron" TEXT,
        "id" INTEGER PRIMARY KEY AUTOINCREMENT NOT NULL
      )
      """,
      "INSERT INTO new_schedules (#{@columns}) SELECT #{@columns} FROM schedules",
      "DROP TABLE schedules",
      "ALTER TABLE new_schedules RENAME TO schedules",
      "CREATE INDEX schedules_instance_id_index ON schedules (instance_id)"
    ]
  end
end
