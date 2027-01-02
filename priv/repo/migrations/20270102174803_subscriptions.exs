defmodule CloudScheduler.Repo.Migrations.Subscriptions do
  @moduledoc """
  People can subscribe to an instance. What became of each person's direct message about a stop
  is kept for each of them, in place of the one that a run had for the holder of the lock.
  """

  use Ecto.Migration

  def up do
    create table(:subscriptions, primary_key: false) do
      add :user_id,
          references(:users, column: :id, name: "subscriptions_user_id_fkey", type: :uuid),
          null: false

      add :instance_id,
          references(:instances,
            column: :id,
            name: "subscriptions_instance_id_fkey",
            type: :uuid,
            on_delete: :delete_all
          ),
          null: false

      add :end_on_stop, :boolean, null: false
      add :id, :uuid, null: false, primary_key: true
    end

    create unique_index(:subscriptions, [:instance_id, :user_id],
             name: "subscriptions_one_each_index"
           )

    create table(:personal_alerts, primary_key: false) do
      add :user_id,
          references(:users, column: :id, name: "personal_alerts_user_id_fkey", type: :uuid),
          null: false

      add :run_id,
          references(:runs,
            column: :id,
            name: "personal_alerts_run_id_fkey",
            type: :bigint,
            on_delete: :delete_all
          ),
          null: false

      add :late_as, :text
      add :error, :text
      add :told_at, :utc_datetime_usec
      add :id, :uuid, null: false, primary_key: true
    end

    create unique_index(:personal_alerts, [:run_id, :user_id],
             name: "personal_alerts_one_each_index"
           )

    execute(&carry_over/0)

    alter table(:runs) do
      remove :late_holder_id
      remove :dm_error
      remove :told_holder_id
    end
  end

  # So that an update just before a stop, or just after one, tells nobody twice and forgets nobody.
  defp carry_over do
    %{rows: rows} =
      repo().query!("""
      SELECT r.id, r.told_holder_id, r.late_holder_id, r.dm_error, i.locked_by_id
      FROM runs r JOIN instances i ON i.id = r.instance_id
      WHERE r.status NOT IN ('ended', 'failed') OR r.late_holder_id IS NOT NULL
      """)

    now = DateTime.to_iso8601(DateTime.utc_now())

    for [run, told, late, error, holder] <- rows do
      if told, do: insert(run, told, now, nil, if(told == late, do: "holder"))

      waits = late || (error && holder)
      if waits && waits != told, do: insert(run, waits, nil, error, if(late, do: "holder"))
    end
  end

  defp insert(run, user, told_at, error, late_as) do
    repo().query!(
      "INSERT INTO personal_alerts (id, run_id, user_id, told_at, error, late_as) VALUES (?, ?, ?, ?, ?, ?)",
      [Ecto.UUID.generate(), run, user, told_at, error, late_as]
    )
  end

  # The older app only knows of the holder of the lock.
  def down do
    alter table(:runs) do
      add :told_holder_id, :uuid
      add :dm_error, :text

      add :late_holder_id,
          references(:users, column: :id, name: "runs_late_holder_id_fkey", type: :uuid)
    end

    execute """
    UPDATE runs SET
      late_holder_id = (SELECT user_id FROM personal_alerts WHERE run_id = runs.id AND late_as = 'holder'),
      told_holder_id = (
        SELECT a.user_id FROM personal_alerts a JOIN instances i ON i.id = runs.instance_id
        WHERE a.run_id = runs.id AND a.told_at IS NOT NULL
          AND (a.late_as = 'holder' OR a.user_id = i.locked_by_id)
        LIMIT 1
      )
    """

    drop table(:personal_alerts)
    drop table(:subscriptions)
  end
end
