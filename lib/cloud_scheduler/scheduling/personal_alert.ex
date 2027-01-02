defmodule CloudScheduler.Scheduling.PersonalAlert do
  @moduledoc """
  What became of one person's direct message about the stop of a run. Forgotten whenever
  that stop is moved, because another stop is news. SPEC.md, section 6.
  """

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Scheduling,
    data_layer: AshSqlite.DataLayer

  sqlite do
    table "personal_alerts"
    repo CloudScheduler.Repo

    references do
      reference :run, on_delete: :delete
    end
  end

  actions do
    defaults [:read, :destroy]

    create :record do
      accept [:run_id, :user_id, :told_at, :error]
      upsert? true
      upsert_identity :one_each
      upsert_fields [:told_at, :error]
    end

    create :keep_for_late do
      description "They are to be told after the stop has begun, whatever ends with it."
      accept [:run_id, :user_id, :late_as]
      upsert? true
      upsert_identity :one_each
      upsert_fields [:late_as, :error]
      # Why it failed before the stop no longer counts.
      change set_attribute(:error, nil)
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :told_at, :utc_datetime_usec, description: "Nil if that is still to come."
    attribute :error, :string, description: "Why they couldn't be told, so far."

    attribute :late_as, :atom do
      description "What they were when the stop began, if they were still to be told then."
      constraints one_of: [:holder, :subscriber]
    end
  end

  relationships do
    belongs_to :run, CloudScheduler.Scheduling.Run, allow_nil?: false, attribute_type: :integer
    belongs_to :user, CloudScheduler.Accounts.User, allow_nil?: false
  end

  identities do
    identity :one_each, [:run_id, :user_id]
  end
end
