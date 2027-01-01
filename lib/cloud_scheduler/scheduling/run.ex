defmodule CloudScheduler.Scheduling.Run do
  @moduledoc """
  One period of an instance being on. It is open until it is `ended` or `failed`,
  and an instance has at most one open run.
  """

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Scheduling,
    data_layer: AshSqlite.DataLayer,
    extensions: [AshJsonApi.Resource]

  alias CloudScheduler.Accounts.User
  alias CloudScheduler.Inventory.Instance
  alias CloudScheduler.Operations.PowerAction
  alias CloudScheduler.Scheduling.{Commands, Schedule}

  @open [:starting, :running, :stopping, :stop_failed]

  # A hundred years, which keeps typing mistakes from breaking the calendar.
  @longest 100 * 365 * 24 * 60

  @override "Admins can change an instance that someone else has locked, if this is true."

  json_api do
    type "run"

    default_fields [
      :origin,
      :status,
      :started_at,
      :stop_mode,
      :stop_at,
      :last_touched_by_email,
      :ended_at,
      :end_reason
    ]
  end

  sqlite do
    table "runs"
    repo CloudScheduler.Repo

    references do
      reference :instance, on_delete: :delete
      # History outlives the schedule.
      reference :schedule, on_delete: :nilify
    end

    custom_indexes do
      index [:instance_id],
        name: "runs_one_open_run_index",
        unique: true,
        where: "status IN ('starting', 'running', 'stopping', 'stop_failed')"

      index [:instance_id, :id]
      index [:ended_at]
    end
  end

  actions do
    # Only for tidying up. The API has no way to it.
    defaults [:read, :destroy]

    read :for_instance do
      description "An instance's runs, newest first."
      argument :instance_id, :uuid, allow_nil?: false
      filter expr(instance_id == ^arg(:instance_id))
      prepare build(sort: [id: :desc])
    end

    # The same, for the JSON API. Runs pile up over an instance's life, so the API always
    # pages them, at most 100 at a time, however large a page is asked for. Code inside the
    # app uses `:for_instance` and still reads a plain list.
    read :api_for_instance do
      description "An instance's runs for the API, newest first, in pages of at most 100."
      argument :instance_id, :uuid, allow_nil?: false
      filter expr(instance_id == ^arg(:instance_id))
      prepare build(sort: [id: :desc])

      pagination offset?: true,
                 default_limit: 100,
                 max_page_size: 100,
                 required?: true,
                 countable: true
    end

    read :open do
      argument :instance_id, :uuid, allow_nil?: false
      filter expr(instance_id == ^arg(:instance_id) and status in ^@open)
    end

    read :open_in_account do
      argument :account_id, :uuid, allow_nil?: false
      filter expr(instance.account_id == ^arg(:account_id) and status in ^@open)
    end

    read :due do
      argument :now, :utc_datetime_usec, allow_nil?: false
      filter expr(status == :running and stop_mode == :at and stop_at <= ^arg(:now))
    end

    read :next_to_stop do
      description "The one that stops soonest after `now`."
      get? true
      argument :now, :utc_datetime_usec, allow_nil?: false
      filter expr(status == :running and stop_mode == :at and stop_at > ^arg(:now))
      prepare build(sort: [stop_at: :asc], limit: 1)
    end

    read :to_warn do
      description "Those that stop by `until`, and still have someone to be told."
      argument :now, :utc_datetime_usec, allow_nil?: false
      argument :until, :utc_datetime_usec, allow_nil?: false

      filter expr(
               status == :running and stop_mode == :at and
                 stop_at > ^arg(:now) and stop_at <= ^arg(:until) and
                 (is_nil(warned_at) or not is_nil(instance.locked_by_id))
             )
    end

    read :late do
      description "Those whose stop began late, after `since`, and still have someone to be told."
      argument :since, :utc_datetime_usec, allow_nil?: false

      filter expr(
               status in [:stopping, :ended] and late_stop_at > ^arg(:since) and
                 (is_nil(warned_at) or
                    (not is_nil(late_holder_id) and
                       (is_nil(told_holder_id) or told_holder_id != late_holder_id)))
             )
    end

    update :record_warning do
      description "Fails as stale if the stop has been moved since the run was read."

      accept [
        :warned_at,
        :told_channels,
        :warn_error,
        :told_holder_id,
        :knew_holder_id,
        :dm_error
      ]

      argument :seen_stop_at, :utc_datetime_usec, allow_nil?: false
      require_atomic? false

      change filter(
               expr(
                 (status == :running or not is_nil(late_stop_at)) and
                   stop_at == ^arg(:seen_stop_at)
               )
             )
    end

    create :create do
      accept [
        :instance_id,
        :origin,
        :status,
        :started_at,
        :stop_mode,
        :stop_at,
        :last_touched_by_id,
        :schedule_id,
        :timezone,
        :told_holder_id,
        :knew_holder_id
      ]
    end

    update :update do
      accept [
        :status,
        :stop_mode,
        :stop_at,
        :last_touched_by_id,
        :warned_at,
        :told_channels,
        :warn_error,
        :told_holder_id,
        :knew_holder_id,
        :dm_error,
        :came_on_at,
        :late_stop_at,
        :late_holder_id,
        :ended_at,
        :end_reason
      ]

      require_atomic? false
    end

    update :begin_due_stop do
      description "Fails as stale if the stop has been moved since the run was read."
      accept []
      argument :now, :utc_datetime_usec, allow_nil?: false
      require_atomic? false
      change filter(expr(status == :running and stop_mode == :at and stop_at <= ^arg(:now)))
      change set_attribute(:status, :stopping)
    end

    # What users do. Each returns the run.

    action :start, :struct do
      description """
      Starts an instance. The stop is `minutes` from now, or at `stop_at`, or never
      with a `stop_mode` of `indefinite`. With none of them it is the default length.
      An instance that is on already keeps its run, with its stop moved.
      """

      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      argument :minutes, :integer, constraints: [min: 1, max: @longest]
      argument :stop_at, :utc_datetime_usec
      argument :stop_mode, :atom, constraints: [one_of: [:at, :indefinite]]
      argument :override_lock, :boolean, description: @override
      run fn input, context -> Commands.start(input.arguments, context.actor) end
    end

    action :set_stop_time, :struct do
      description "Moves the stop to `stop_at`, or to never with a `stop_mode` of `indefinite`."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      argument :stop_at, :utc_datetime_usec
      argument :stop_mode, :atom, constraints: [one_of: [:at, :indefinite]]
      argument :override_lock, :boolean, description: @override
      run fn input, context -> Commands.set_stop_time(input.arguments, context.actor) end
    end

    action :extend, :struct do
      description "Moves the stop later by this many minutes, or earlier if it is less than 0."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      argument :minutes, :integer, allow_nil?: false, constraints: [min: -@longest, max: @longest]
      argument :override_lock, :boolean, description: @override
      run fn input, context -> Commands.extend(input.arguments, context.actor) end
    end

    action :follow_schedule, :struct do
      description "Moves the stop back to the end of the scheduled time that is under way now."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      argument :override_lock, :boolean, description: @override
      run fn input, context -> Commands.follow_schedule(input.arguments, context.actor) end
    end

    action :stop, :struct do
      description "Stops an instance now."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      argument :override_lock, :boolean, description: @override
      run fn input, context -> Commands.stop(input.arguments, context.actor) end
    end
  end

  validations do
    validate present(:stop_at), where: attribute_equals(:stop_mode, :at)
    validate absent(:stop_at), where: attribute_equals(:stop_mode, :indefinite)
  end

  attributes do
    # A number, so that runs have an order even when they start at the same moment.
    integer_primary_key :id

    attribute :origin, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:cron, :one_off, :external]
    end

    attribute :status, :atom do
      allow_nil? false
      public? true
      constraints one_of: @open ++ [:ended, :failed]
    end

    attribute :started_at, :utc_datetime_usec, allow_nil?: false, public?: true

    attribute :stop_mode, :atom do
      allow_nil? false
      public? true
      constraints one_of: [:at, :indefinite]
    end

    attribute :stop_at, :utc_datetime_usec, public?: true

    attribute :timezone, :string do
      description "The schedule's, kept because the schedule can be gone before the run is over."
    end

    attribute :warned_at, :utc_datetime_usec do
      description "When the last of its channels was told about the stop."
    end

    attribute :told_channels, {:array, :string} do
      description "Those that have been told so far, which aren't told again."
      allow_nil? false
      default []
    end

    attribute :warn_error, :string do
      description "Why a channel couldn't be told, so far."
    end

    attribute :told_holder_id, :uuid do
      description """
      The user who needs no message about this stop any more if they hold the lock. They got
      theirs, or it was already near when they set it or locked the instance.
      """
    end

    attribute :knew_holder_id, :uuid do
      description """
      The user who set this stop, or locked the instance, when it was already nearer than
      their own time. They get their message with the channel's, or none if they are also
      `told_holder_id`.
      """
    end

    attribute :dm_error, :string do
      description "Why whoever holds the lock couldn't be told, so far."
    end

    attribute :came_on_at, :utc_datetime_usec do
      description "When its start was confirmed. A stop before that has to wait, and isn't late."
    end

    attribute :late_stop_at, :utc_datetime_usec do
      description "When the stop began, if that was late. Then people are told so."
    end

    attribute :ended_at, :utc_datetime_usec, public?: true

    attribute :end_reason, :atom do
      public? true

      constraints one_of: [
                    :scheduled_stop,
                    :user_stop,
                    :external_stop,
                    :unmanaged,
                    :account_off,
                    :gone,
                    :start_failed,
                    :dry_run
                  ]
    end
  end

  relationships do
    belongs_to :instance, Instance, allow_nil?: false
    belongs_to :last_touched_by, User
    belongs_to :schedule, Schedule, attribute_type: :integer

    # Whoever held the lock when a late stop began, because the lock can end with the stop.
    belongs_to :late_holder, User

    has_many :power_actions, PowerAction, sort: [id: :asc]
  end

  calculations do
    calculate :last_touched_by_email, :string, expr(last_touched_by.email), public?: true
  end

  def open_statuses, do: @open
end
