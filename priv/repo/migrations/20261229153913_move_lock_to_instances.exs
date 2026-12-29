defmodule CloudScheduler.Repo.Migrations.MoveLockToInstances do
  @moduledoc """
  A lock belonged to a run, and now it belongs to the instance, so that it can outlive a
  stop. The locks of the runs that are still open are carried over.
  """

  use Ecto.Migration

  @open "status IN ('starting', 'running', 'stopping', 'stop_failed')"

  def up do
    alter table(:instances) do
      add :unlock_on_stop, :boolean, null: false, default: true

      add :locked_by_id,
          references(:users, column: :id, name: "instances_locked_by_id_fkey", type: :uuid)
    end

    execute """
    UPDATE instances SET locked_by_id =
      (SELECT runs.locked_by_id FROM runs WHERE runs.instance_id = instances.id AND #{@open})
    """

    alter table(:runs) do
      remove :locked_by_id
    end
  end

  def down do
    alter table(:runs) do
      add :locked_by_id,
          references(:users, column: :id, name: "runs_locked_by_id_fkey", type: :uuid)
    end

    execute """
    UPDATE runs SET locked_by_id =
      (SELECT instances.locked_by_id FROM instances WHERE instances.id = runs.instance_id)
    WHERE #{@open}
    """

    alter table(:instances) do
      remove :locked_by_id
      remove :unlock_on_stop
    end
  end
end
