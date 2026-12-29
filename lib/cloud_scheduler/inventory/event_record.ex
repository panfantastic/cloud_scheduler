defmodule CloudScheduler.Inventory.EventRecord do
  @moduledoc """
  One message that arrived in an event queue, or one difference that the app found by
  itself, and what it did about it. Kept for a while, for the people who set up the accounts. Nothing in the app depends on it.
  """

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Inventory,
    data_layer: AshSqlite.DataLayer

  sqlite do
    table "event_records"
    repo CloudScheduler.Repo
    # For the lines from before there were others.
    migration_defaults source: ~S("event")

    references do
      reference :account, on_delete: :delete
    end

    custom_indexes do
      index [:account_id, :last_received_at]
    end
  end

  actions do
    defaults [:read, :destroy]

    read :newest do
      description "An account's events, newest first. `upto` leaves out those that came later."
      argument :account_id, :uuid, allow_nil?: false
      argument :upto, :integer
      filter expr(account_id == ^arg(:account_id))
      filter expr(is_nil(^arg(:upto)) or id <= ^arg(:upto))
      prepare build(sort: [id: :desc])
    end

    create :create do
      accept [
        :account_id,
        :message_id,
        :source,
        :kind,
        :region,
        :instance_id,
        :detail,
        :happened_at,
        :not_before,
        :received_at,
        :last_received_at,
        :outcome,
        :note
      ]
    end

    update :again do
      description "The queue delivered the same message once more."
      accept [:last_received_at, :outcome, :note]
      require_atomic? false
      change atomic_update(:deliveries, expr(deliveries + 1))
    end
  end

  attributes do
    integer_primary_key :id

    attribute :message_id, :string, allow_nil?: false

    attribute :source, :atom do
      description "An event, a poll, or the app itself when it was about to start or stop one."
      allow_nil? false
      default :event
      constraints one_of: [:event, :poll, :app]
    end

    attribute :kind, :atom do
      allow_nil? false

      constraints one_of: [
                    :state_change,
                    :tag_change,
                    :other,
                    :found,
                    :terminated,
                    :started,
                    :stopped
                  ]
    end

    attribute :region, :string
    attribute :instance_id, :string

    attribute :detail, :string do
      description "The state, the tags that changed, or what kind of message it was."
    end

    attribute :happened_at, :utc_datetime_usec, description: "What the event says."

    attribute :not_before, :utc_datetime_usec,
      description: "Without an event, when the app last looked and it hadn't happened yet."

    attribute :received_at, :utc_datetime_usec, allow_nil?: false
    attribute :last_received_at, :utc_datetime_usec, allow_nil?: false
    attribute :deliveries, :integer, allow_nil?: false, default: 1

    attribute :outcome, :atom do
      allow_nil? false
      constraints one_of: [:read, :ignored, :failed]
    end

    attribute :note, :string, allow_nil?: false
  end

  relationships do
    belongs_to :account, CloudScheduler.Inventory.CloudAccount, allow_nil?: false
  end

  identities do
    identity :unique_message, [:account_id, :message_id]
  end
end
