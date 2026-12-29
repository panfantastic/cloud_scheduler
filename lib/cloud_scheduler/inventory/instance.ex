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

  alias CloudScheduler.Inventory.Instance.ListFilter
  alias CloudScheduler.Scheduling.{Run, Schedule}

  json_api do
    type "instance"
    includes [:open_run, :schedules]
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
  end

  attributes do
    uuid_primary_key :id

    attribute :external_id, :string, allow_nil?: false, public?: true
    attribute :region, :string, allow_nil?: false, public?: true
    attribute :name, :string, public?: true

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
  end

  relationships do
    # Not public: the API could be asked to filter on an account's details.
    belongs_to :account, CloudScheduler.Inventory.CloudAccount, allow_nil?: false

    has_one :open_run, Run do
      public? true
      filter expr(status in ^Run.open_statuses())
    end

    has_many :schedules, Schedule do
      public? true
      sort id: :asc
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
             normalize(instance.tags[key]) == if(value == @none, do: "", else: value)
           end)
         end)
         |> Enum.sort_by(&{normalize(&1.name || &1.external_id), &1.external_id})}
      end)
    end

    defp matches_search?(instance, search, tags) do
      Enum.any?(
        [instance.name, instance.external_id | Enum.map(tags, &instance.tags[&1])],
        &String.contains?(normalize(&1), search)
      )
    end

    defp normalize(nil), do: ""
    defp normalize(value), do: value |> to_string() |> String.trim() |> String.downcase()
  end
end
