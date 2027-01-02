defmodule CloudScheduler.Inventory.Subscription do
  @moduledoc """
  Someone who wants a direct message before an instance stops, without locking it. SPEC.md,
  section 5.
  """

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Inventory,
    data_layer: AshSqlite.DataLayer

  sqlite do
    table "subscriptions"
    repo CloudScheduler.Repo

    references do
      reference :instance, on_delete: :delete
    end
  end

  actions do
    defaults [:read, :destroy]

    create :create do
      accept [:instance_id, :user_id]
      # A second press changes nothing, and so leaves the tick as it is.
      upsert? true
      upsert_identity :one_each
      upsert_fields [:user_id]
    end

    update :set_end_on_stop do
      accept [:end_on_stop]
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :end_on_stop, :boolean do
      description "Whether it ends when the instance stops."
      allow_nil? false
      default true
    end
  end

  relationships do
    belongs_to :instance, CloudScheduler.Inventory.Instance, allow_nil?: false
    belongs_to :user, CloudScheduler.Accounts.User, allow_nil?: false
  end

  identities do
    identity :one_each, [:instance_id, :user_id]
  end
end
