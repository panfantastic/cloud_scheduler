defmodule CloudScheduler.Inventory.Instance do
  @moduledoc """
  An instance as the app last read it from its cloud. `managed` and
  `controllable` are worked out on every read and can't be set by anyone.
  """

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Inventory,
    data_layer: AshSqlite.DataLayer,
    extensions: [AshJsonApi.Resource]

  alias CloudScheduler.Accounts.User
  alias CloudScheduler.Inventory.Instance.ListFilter
  alias CloudScheduler.Scheduling.{Commands, Run, Schedule, Subscriptions}

  @override "Admins can change a lock that someone else has set, if this is true."

  json_api do
    type "instance"
    includes [:open_run, :schedules]

    default_fields [
      :external_id,
      :region,
      :name,
      :instance_type,
      :observed_state,
      :last_seen_at,
      :tags,
      :managed,
      :controllable,
      :power_error,
      :power_error_at,
      :locked_by_email,
      :unlock_on_stop,
      :subscribed,
      :unsubscribe_on_stop
    ]
  end

  sqlite do
    table "instances"
    repo CloudScheduler.Repo

    references do
      reference :account, on_delete: :delete
    end
  end

  actions do
    defaults [:read]

    read :list do
      description """
      Instances that still exist, by name. Unmanaged ones are left out unless
      `show_unmanaged` is true.
      """

      argument :show_unmanaged, :boolean, default: false
      argument :search, :string, description: "Part of a name or instance ID."

      argument :tags, :map,
        default: %{},
        description:
          "Tag values to match, such as `tags[environment]=prod`. Ignores case. " <>
            "`(none)` matches instances without the tag."

      argument :search_tags, {:array, :string},
        default: [],
        description: "Tags whose values `search` looks in too."

      filter expr(observed_state != :gone and account.status == :on)
      filter expr(managed == true or ^arg(:show_unmanaged) == true)
      prepare ListFilter
    end

    read :in_region do
      argument :account_id, :uuid, allow_nil?: false
      argument :region, :string, allow_nil?: false
      filter expr(account_id == ^arg(:account_id) and region == ^arg(:region))
    end

    create :observe do
      description "Records what the cloud says about an instance."
      accept [:account_id, :external_id, :region, :observed_state, :last_seen_at, :tags]
      argument :info, :struct, constraints: [instance_of: CloudScheduler.Provider.InstanceInfo]
      upsert? true
      upsert_identity :unique_external_id

      upsert_fields [
        :region,
        :name,
        :instance_type,
        :observed_state,
        :last_seen_at,
        :tags,
        :managed,
        :controllable
      ]

      change CloudScheduler.Inventory.Instance.FromInfo
    end

    update :mark_gone do
      accept [:last_seen_at]
      change set_attribute(:observed_state, :gone)
    end

    update :set_power_error do
      description "Records why a start or stop was given up on. Nil clears it."
      accept [:power_error, :power_error_at]
    end

    update :set_lock do
      accept [:locked_by_id, :unlock_on_stop]
    end

    # What users do about the lock. Each returns the instance.

    action :lock, :struct do
      description "Locks an instance that is on, until it stops. Only you and admins can change it then."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      run fn input, context -> Commands.lock(input.arguments, context.actor) end
    end

    action :unlock, :struct do
      description "Takes a lock away. Works while the instance is off too."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      argument :override_lock, :boolean, description: @override
      run fn input, context -> Commands.unlock(input.arguments, context.actor) end
    end

    action :set_unlock_on_stop, :struct do
      description "Whether the lock ends when the instance next stops. If not, it stays until someone unlocks it."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      argument :unlock_on_stop, :boolean, allow_nil?: false
      argument :override_lock, :boolean, description: @override
      run fn input, context -> Commands.set_unlock_on_stop(input.arguments, context.actor) end
    end

    # These change nothing for anyone else, so a lock doesn't matter.

    action :subscribe, :struct do
      description "You get a direct message before the instance stops. Works while it is off or locked too."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      run fn input, context -> Subscriptions.subscribe(input.arguments, context.actor) end
    end

    action :unsubscribe, :struct do
      description "Ends your own subscription."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      run fn input, context -> Subscriptions.unsubscribe(input.arguments, context.actor) end
    end

    action :set_unsubscribe_on_stop, :struct do
      description "Whether your subscription ends when the instance next stops. If not, it stays until you end it."
      constraints instance_of: __MODULE__
      argument :instance_id, :uuid, allow_nil?: false
      argument :unsubscribe_on_stop, :boolean, allow_nil?: false
      run fn input, context -> Subscriptions.set_end_on_stop(input.arguments, context.actor) end
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :external_id, :string, allow_nil?: false, public?: true
    attribute :region, :string, allow_nil?: false, public?: true
    attribute :name, :string, public?: true

    attribute :instance_type, :string do
      description "Such as t3.micro. Empty until the instance is read again after an update."
      public? true
    end

    attribute :observed_state, :atom do
      allow_nil? false
      public? true

      constraints one_of: [
                    :pending,
                    :running,
                    :stopping,
                    :stopped,
                    :shutting_down,
                    :terminated,
                    :gone
                  ]
    end

    attribute :last_seen_at, :utc_datetime_usec, allow_nil?: false, public?: true
    attribute :tags, :map, allow_nil?: false, public?: true, default: %{}
    attribute :managed, :boolean, allow_nil?: false, public?: true
    attribute :controllable, :boolean, allow_nil?: false, public?: true
    attribute :power_error, :string, public?: true
    attribute :power_error_at, :utc_datetime_usec, public?: true

    attribute :unlock_on_stop, :boolean do
      description "Whether the lock, if there is one, ends when the instance stops."
      allow_nil? false
      public? true
      default true
    end
  end

  relationships do
    # Not public: the API could be asked to filter on an account's details.
    belongs_to :account, CloudScheduler.Inventory.CloudAccount, allow_nil?: false

    belongs_to :locked_by, User

    # Not public: everyone only sees their own.
    has_many :subscriptions, CloudScheduler.Inventory.Subscription

    has_one :open_run, Run do
      public? true
      filter expr(status in ^Run.open_statuses())
    end

    has_many :schedules, Schedule do
      public? true
      sort id: :asc
    end
  end

  calculations do
    calculate :locked_by_email, :string, expr(locked_by.email), public?: true

    calculate :subscribed, :boolean, expr(exists(subscriptions, user_id == ^actor(:id))) do
      description "Whether you are subscribed to it. Nobody else's subscription is shown."
      public? true
    end

    calculate :unsubscribe_on_stop,
              :boolean,
              expr(not exists(subscriptions, user_id == ^actor(:id) and end_on_stop == false)) do
      description "Whether your subscription, if you have one, ends when the instance stops."
      public? true
    end
  end

  identities do
    identity :unique_external_id, [:account_id, :external_id]
  end

  defmodule FromInfo do
    @moduledoc false
    use Ash.Resource.Change

    alias CloudScheduler.Inventory.Rules

    @impl true
    def change(changeset, _opts, _context) do
      info = Ash.Changeset.get_argument(changeset, :info)

      Ash.Changeset.force_change_attributes(changeset, %{
        external_id: info.external_id,
        region: info.region,
        name: info.tags["Name"],
        instance_type: info.instance_type,
        observed_state: info.state,
        tags: info.tags,
        managed: Rules.managed?(info.tags),
        controllable: Rules.controllable?(info)
      })
    end
  end

  defmodule ListFilter do
    @moduledoc """
    The parts of the list's filter that look inside tags, done here and not in SQL
    so that they work the same on any database.
    """
    use Ash.Resource.Preparation

    alias CloudScheduler.Inventory.ListField

    @none "(none)"
    def none, do: @none

    @impl true
    def prepare(query, _opts, _context) do
      search = query |> Ash.Query.get_argument(:search) |> normalize()

      wanted =
        for {key, value} <- Ash.Query.get_argument(query, :tags) || %{},
            normalize(value) != "",
            do: {to_string(key), normalize(value)}

      search_tags = Ash.Query.get_argument(query, :search_tags)

      Ash.Query.after_action(query, fn _query, instances ->
        {:ok,
         instances
         |> Ash.load!(:account)
         # A region that was taken off its account is no longer read.
         |> Enum.filter(&(&1.region in &1.account.regions))
         |> Enum.filter(&matches_search?(&1, search, search_tags))
         |> Enum.filter(fn instance ->
           Enum.all?(wanted, fn {key, value} ->
             normalize(ListField.value(instance, key)) == if(value == @none, do: "", else: value)
           end)
         end)
         |> Enum.sort_by(&{normalize(&1.name || &1.external_id), &1.external_id})}
      end)
    end

    defp matches_search?(instance, search, tags) do
      Enum.any?(
        [instance.name, instance.external_id | Enum.map(tags, &ListField.value(instance, &1))],
        &String.contains?(normalize(&1), search)
      )
    end

    defp normalize(nil), do: ""
    defp normalize(value), do: value |> to_string() |> String.trim() |> String.downcase()
  end
end
