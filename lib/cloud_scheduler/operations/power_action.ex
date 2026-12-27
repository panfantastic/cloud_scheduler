defmodule CloudScheduler.Operations.PowerAction do
  @moduledoc """
  A start or stop to send, or a record that the stop time was moved (`adjust`).

  A start or stop is `pending` until the cloud accepts it, then `sent`, and `done`
  only once the cloud reports the new state.
  """

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Operations,
    data_layer: AshSqlite.DataLayer

  sqlite do
    table "power_actions"
    repo CloudScheduler.Repo

    references do
      reference :run, on_delete: :delete
    end

    custom_indexes do
      index [:run_id]
    end
  end

  actions do
    defaults [:read]

    read :open do
      description "Starts and stops that aren't finished, oldest first."
      filter expr(action in [:start, :stop] and status in [:pending, :sent])
      prepare build(sort: [id: :asc], load: [:run])
    end

    create :create do
      accept [
        :run_id,
        :action,
        :requested_by_id,
        :source,
        :old_stop_at,
        :new_stop_at,
        :new_stop_mode,
        :status,
        :requested_at,
        :timed_from,
        :next_attempt_at
      ]
    end

    update :update do
      accept [:status, :attempts, :timed_from, :next_attempt_at, :error]
      require_atomic? false
    end
  end

  attributes do
    integer_primary_key :id

    attribute :action, :atom do
      allow_nil? false
      constraints one_of: [:start, :stop, :adjust]
    end

    attribute :source, :atom do
      description "What asked for it: a user, or a time that came."
      allow_nil? false
      constraints one_of: [:user, :cron, :reconciler]
    end

    attribute :old_stop_at, :utc_datetime_usec
    attribute :new_stop_at, :utc_datetime_usec
    attribute :new_stop_mode, :atom, constraints: [one_of: [:at, :indefinite]]

    attribute :status, :atom do
      allow_nil? false
      constraints one_of: [:pending, :sent, :done, :failed, :dry_run]
    end

    attribute :requested_at, :utc_datetime_usec, allow_nil?: false

    attribute :timed_from, :utc_datetime_usec do
      description """
      What the tries and giving up are timed from: the request, or for one that had
      to wait before it could be sent, the end of the wait.
      """

      allow_nil? false
    end

    attribute :attempts, :integer, allow_nil?: false, default: 0
    attribute :next_attempt_at, :utc_datetime_usec
    attribute :error, :string
  end

  relationships do
    belongs_to :run, CloudScheduler.Scheduling.Run, attribute_type: :integer, allow_nil?: false
    belongs_to :requested_by, CloudScheduler.Accounts.User
  end
end
