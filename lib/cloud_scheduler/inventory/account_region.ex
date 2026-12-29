defmodule CloudScheduler.Inventory.AccountRegion do
  @moduledoc "When one region of an account was last heard from, and what went wrong."

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Inventory,
    data_layer: AshSqlite.DataLayer

  sqlite do
    table "account_regions"
    repo CloudScheduler.Repo

    references do
      reference :account, on_delete: :delete
    end
  end

  actions do
    defaults [:read]

    create :record_poll do
      description "A poll finished, with an error if it failed."
      accept [:account_id, :region, :last_polled_at, :last_error]
      upsert? true
      upsert_identity :unique_region
      upsert_fields [:last_polled_at, :last_error]
    end

    create :record_read do
      description "All of its instances were read, so whatever turns up later is new."
      accept [:account_id, :region, :last_read_at]
      upsert? true
      upsert_identity :unique_region
      upsert_fields [:last_read_at]
    end

    create :record_event do
      description "An event was handled. An error stays until a poll has worked."
      accept [:account_id, :region, :last_event_at]
      upsert? true
      upsert_identity :unique_region
      upsert_fields [:last_event_at]
    end

    create :record_queue_error do
      description "Whether the region's event queue could be read. Polling goes on either way."
      accept [:account_id, :region, :queue_error]
      upsert? true
      upsert_identity :unique_region
      upsert_fields [:queue_error]
    end

    create :record_error do
      accept [:account_id, :region, :last_error]
      upsert? true
      upsert_identity :unique_region
      upsert_fields [:last_error]
    end
  end

  attributes do
    uuid_primary_key :id
    attribute :region, :string, allow_nil?: false
    attribute :last_event_at, :utc_datetime_usec
    attribute :last_polled_at, :utc_datetime_usec
    attribute :last_read_at, :utc_datetime_usec, description: "The last poll that worked."
    attribute :last_error, :string
    attribute :queue_error, :string
  end

  relationships do
    belongs_to :account, CloudScheduler.Inventory.CloudAccount, allow_nil?: false
  end

  identities do
    identity :unique_region, [:account_id, :region]
  end
end
