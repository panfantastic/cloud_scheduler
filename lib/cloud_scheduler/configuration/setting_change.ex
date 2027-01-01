defmodule CloudScheduler.Configuration.SettingChange do
  @moduledoc "One change of one setting. The latest for a name is its value."

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Configuration,
    data_layer: AshSqlite.DataLayer

  sqlite do
    table "setting_changes"
    repo CloudScheduler.Repo
  end

  actions do
    defaults [:read]

    read :latest_first do
      prepare build(sort: [id: :desc], load: [:changed_by])
    end

    create :create do
      accept [:name, :old_value, :value, :changed_by_id, :changed_at]
    end
  end

  attributes do
    integer_primary_key :id

    attribute :name, :atom do
      allow_nil? false
      constraints one_of: CloudScheduler.Configuration.Rules.names() ++ [:list_layout]
    end

    # Empty when there is no default channel, or no tag that silences.
    attribute :old_value, :string, allow_nil?: false, constraints: [allow_empty?: true]
    attribute :value, :string, allow_nil?: false, constraints: [allow_empty?: true]
    attribute :changed_at, :utc_datetime_usec, allow_nil?: false
  end

  relationships do
    # Nil only for an arrangement of the list that came from the accounts' old grouping.
    belongs_to :changed_by, CloudScheduler.Accounts.User
  end
end
