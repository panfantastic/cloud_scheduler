defmodule CloudScheduler.Inventory do
  @moduledoc """
  The cloud accounts and what is in them, kept up to date by
  `CloudScheduler.Inventory.Poller` and `CloudScheduler.Inventory.Events`.
  """

  use Ash.Domain, otp_app: :cloud_scheduler, extensions: [AshJsonApi.Domain]

  alias CloudScheduler.Inventory.{
    AccountRegion,
    CloudAccount,
    EventRecord,
    Instance,
    Subscription
  }

  json_api do
    routes do
      base_route "/instances", Instance do
        index :list
        get :read
        post :lock, route: "/:instance_id/lock"
        post :unlock, route: "/:instance_id/unlock"
        post :set_unlock_on_stop, route: "/:instance_id/unlock-on-stop"
        post :subscribe, route: "/:instance_id/subscribe"
        post :unsubscribe, route: "/:instance_id/unsubscribe"
        post :set_unsubscribe_on_stop, route: "/:instance_id/unsubscribe-on-stop"
      end
    end
  end

  resources do
    resource CloudAccount do
      define :list_accounts, action: :list
      define :list_kept_accounts, action: :list_kept
      define :get_account, action: :read, get_by: [:id]
      define :get_account_by_ref, action: :read, get_by: [:account_ref], not_found_error?: false
      define :create_account, action: :create
      define :update_account, action: :update
      define :restore_account, action: :restore
      define :set_account_status, action: :set_status, args: [:status]
    end

    resource AccountRegion do
      define :record_poll, args: [:account_id, :region, :last_polled_at, :last_error]
      define :record_read, args: [:account_id, :region, :last_read_at]
      define :record_event, args: [:account_id, :region, :last_event_at]
      define :record_queue_error, args: [:account_id, :region, :queue_error]
      define :record_error, args: [:account_id, :region, :last_error]
    end

    resource EventRecord do
      define :list_events, action: :newest, args: [:account_id, {:optional, :upto}]

      define :get_event_record,
        action: :read,
        get_by: [:account_id, :message_id],
        not_found_error?: false

      define :create_event_record, action: :create
      define :event_came_again, action: :again
    end

    resource Instance do
      define :list_instances, action: :list
      define :get_instance, action: :read, get_by: [:id]

      define :get_instance_by_external_id,
        action: :read,
        get_by: [:account_id, :external_id],
        not_found_error?: false

      define :find_instances, action: :read
      define :instances_in_region, action: :in_region, args: [:account_id, :region]
      define :observe_instance, action: :observe
      define :mark_gone, args: [:last_seen_at]
      define :set_power_error, args: [:power_error, :power_error_at]
      define :set_lock, args: [:locked_by_id, :unlock_on_stop]
      define :lock_instance, action: :lock, args: [:instance_id]
      define :unlock_instance, action: :unlock, args: [:instance_id]
      define :set_unlock_on_stop, args: [:instance_id, :unlock_on_stop]
      define :subscribe_to_instance, action: :subscribe, args: [:instance_id]
      define :unsubscribe_from_instance, action: :unsubscribe, args: [:instance_id]
      define :set_unsubscribe_on_stop, args: [:instance_id, :unsubscribe_on_stop]
    end

    resource Subscription do
      define :get_subscription,
        action: :read,
        get_by: [:instance_id, :user_id],
        not_found_error?: false

      define :create_subscription, action: :create
      define :delete_subscription, action: :destroy
      define :set_end_on_stop, args: [:end_on_stop]
    end
  end

  @topic "inventory"

  @typedoc "One account by its ID, or `:all` of them."
  @type scope :: String.t() | :all

  @doc "Options for a query of things with an `instance`, to leave out other accounts."
  def only(scope, path \\ [])
  def only(:all, _path), do: []

  def only(account_id, path) do
    filter = Enum.reduce(Enum.reverse(path), [instance: [account_id: account_id]], &[{&1, &2}])
    [query: [filter: filter]]
  end

  @doc "Sends `:inventory_changed` to the caller whenever anything here changes."
  def subscribe, do: Phoenix.PubSub.subscribe(CloudScheduler.PubSub, @topic)

  def broadcast_change do
    Phoenix.PubSub.broadcast(CloudScheduler.PubSub, @topic, :inventory_changed)
  end
end
