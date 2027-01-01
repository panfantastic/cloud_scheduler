defmodule CloudScheduler.Repo.Migrations.AlwaysTellHolder do
  @moduledoc "Whoever holds a lock is told of every stop, also of one that they knew of."

  use Ecto.Migration

  def up do
    # Until now someone who knew of a near stop counted as told. They are told now.
    execute """
    UPDATE runs SET told_holder_id = NULL
    WHERE told_holder_id = knew_holder_id AND status IN ('starting', 'running')
    """

    alter table(:runs) do
      remove :knew_holder_id
    end
  end

  def down do
    alter table(:runs) do
      add :knew_holder_id, :uuid
    end
  end
end
