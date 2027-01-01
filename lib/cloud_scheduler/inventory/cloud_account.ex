defmodule CloudScheduler.Inventory.CloudAccount do
  @moduledoc "A cloud account the app looks after, and the role it assumes there."

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Inventory,
    data_layer: AshSqlite.DataLayer,
    notifiers: [CloudScheduler.Inventory.ChangeNotifier]

  alias CloudScheduler.Clock
  alias CloudScheduler.Inventory.{AccountRegion, Instance}

  @region ~r/^[a-z]{2,}(-[a-z]+)+-[0-9]+$/

  sqlite do
    table "cloud_accounts"
    repo CloudScheduler.Repo
    # For the accounts that are there already.
    migration_defaults status: "\"on\"", override_default_channel: "false"
  end

  actions do
    defaults [:read]

    default_accept [
      :name,
      :account_ref,
      :role_arn,
      :sts_external_id,
      :regions,
      :event_queue_name,
      :slack_tag_key,
      :specific_slack_channel,
      :override_default_channel
    ]

    read :list do
      description "Those the app looks after now."
      filter expr(status == :on)
      prepare build(sort: [name: :asc], load: [:region_statuses])
    end

    read :list_kept do
      description "Those that haven't been removed."
      filter expr(status != :removed)
      prepare build(sort: [name: :asc], load: [:region_statuses])
    end

    create :create

    update :update do
      require_atomic? false
    end

    update :set_status do
      accept [:status]
      require_atomic? false
      change set_attribute(:status_changed_at, &Clock.now/0)
    end

    update :restore do
      description "Adds an account again that was removed."
      require_atomic? false
      change set_attribute(:status, :on)
      change set_attribute(:status_changed_at, &Clock.now/0)
    end
  end

  changes do
    change CloudScheduler.AlertChannels.CleanSpecific, on: [:create, :update]
  end

  validations do
    validate {__MODULE__.RoleMatchesAccount, []}

    validate match(:event_queue_name, ~r/\A(?=.{1,80}\z)[A-Za-z0-9_-]+(\.fifo)?\z/),
      message: "must be only the queue's name, such as instance-scheduler, not its ARN or URL"
  end

  attributes do
    uuid_primary_key :id

    attribute :name, :string do
      allow_nil? false
      public? true
      # An admin types this. A cap keeps a mistake or a paste from filling the column.
      constraints max_length: 200
    end

    attribute :provider, :atom do
      allow_nil? false
      public? true
      default :aws
      constraints one_of: [:aws]
    end

    attribute :status, :atom do
      description "The app does nothing in an account that isn't on. See `AccountSwitch`."
      allow_nil? false
      default :on
      constraints one_of: [:on, :off, :removed]
    end

    attribute :status_changed_at, :utc_datetime_usec

    attribute :account_ref, :string do
      allow_nil? false
      public? true
      constraints match: ~r/^[0-9]{12}$/
    end

    attribute :role_arn, :string do
      allow_nil? false
      public? true
      constraints match: ~r"^arn:aws[a-z-]*:iam::[0-9]{12}:role/\S+$"
    end

    attribute :sts_external_id, :string, public?: true

    attribute :regions, {:array, :string} do
      allow_nil? false
      public? true
      constraints min_length: 1, remove_nil_items?: true, items: [match: @region]
    end

    attribute :event_queue_name, :string do
      description "The SQS queue with the account's events, in each region. Nil means polling only."
      public? true
    end

    attribute :slack_tag_key, :string do
      public? true
      # An AWS tag key is at most 128 characters.
      constraints max_length: 128
    end

    attribute :specific_slack_channel, :string do
      description "Gets this account's alerts, as well as the default channel in the settings."
      public? true
      constraints max_length: 200
    end

    attribute :override_default_channel, :boolean do
      description "Whether the default channel gets no alerts from this account."
      allow_nil? false
      public? true
      default false
    end
  end

  relationships do
    has_many :region_statuses, AccountRegion, destination_attribute: :account_id
    has_many :instances, Instance, destination_attribute: :account_id
  end

  identities do
    identity :unique_account_ref, [:account_ref], message: "is already here"
  end

  defmodule RoleMatchesAccount do
    @moduledoc false
    use Ash.Resource.Validation

    @impl true
    def validate(changeset, _opts, _context) do
      ref = Ash.Changeset.get_attribute(changeset, :account_ref)
      arn = Ash.Changeset.get_attribute(changeset, :role_arn)

      if is_binary(ref) and is_binary(arn) and Enum.at(String.split(arn, ":"), 4) != ref do
        {:error, field: :role_arn, message: "belongs to a different account"}
      else
        :ok
      end
    end
  end
end
