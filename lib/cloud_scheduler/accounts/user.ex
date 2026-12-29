defmodule CloudScheduler.Accounts.User do
  @moduledoc """
  Someone who has used the app. There is no password: oauth2-proxy signs people
  in, and a user is created the first time their email arrives.
  """

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Accounts,
    data_layer: AshSqlite.DataLayer

  alias CloudScheduler.Accounts.DirectAdmin
  alias CloudScheduler.Settings

  @warn_choices [5, 10, 15, 30, 60, 120]

  sqlite do
    table "users"
    repo CloudScheduler.Repo
  end

  actions do
    defaults [:read]

    create :sign_in do
      description "Finds or creates the user with this email and records the visit."
      accept [:email]
      upsert? true
      upsert_identity :unique_email
      upsert_fields [:last_seen_at]

      change fn changeset, _context ->
        case Ash.Changeset.get_attribute(changeset, :email) do
          nil -> changeset
          email -> Ash.Changeset.force_change_attribute(changeset, :email, String.downcase(email))
        end
      end

      change set_attribute(:last_seen_at, &CloudScheduler.Clock.now/0)
    end

    update :remember_slack do
      description "Keeps the Slack ID that was found, or when none was."
      accept [:slack_user_id, :slack_checked_at]

      # What was looked up. It counts only while that is still what they want.
      argument :contact, :string

      change filter(
               expr(
                 slack_contact == ^arg(:contact) or
                   (is_nil(slack_contact) and is_nil(^arg(:contact)))
               )
             )
    end

    update :set_slack do
      description "Keeps what someone typed about themselves, and who Slack says it is."
      accept [:slack_contact, :slack_user_id, :slack_checked_at]
    end

    update :set_warn_minutes do
      description "Keeps how long before a stop they want to be told."
      accept [:warn_minutes]
      require_attributes [:warn_minutes]
      require_atomic? false
      validate attribute_in(:warn_minutes, @warn_choices)
    end
  end

  attributes do
    uuid_primary_key :id

    attribute :email, :string do
      allow_nil? false
      public? true
      constraints match: ~r/^[^\s@,]+@[^\s@,]+$/
    end

    attribute :slack_contact, :string,
      constraints: [max_length: 250],
      description: "An email or a member ID, when it isn't the email they sign in with."

    attribute :slack_user_id, :string
    attribute :slack_checked_at, :utc_datetime_usec

    attribute :warn_minutes, :integer,
      description: "How long before a stop they get their message. Nil follows the app's setting."

    attribute :last_seen_at, :utc_datetime_usec, allow_nil?: false
  end

  identities do
    identity :unique_email, [:email]
  end

  @doc "How long before a stop someone can choose to be told, in minutes."
  def warn_choices, do: @warn_choices

  @doc "How long before a stop this person is told."
  def warn_minutes(%{warn_minutes: own}), do: own || Settings.warn_minutes()

  @doc "What other people see: \"Priya\" for `priya@example.com`, or \"Admin\"."
  def name(email) do
    if DirectAdmin.email?(email) do
      "Admin"
    else
      email
      |> String.split("@")
      |> hd()
      |> String.split(~r/[._]+/, trim: true)
      |> Enum.map_join(" ", fn <<first::utf8, rest::binary>> ->
        String.upcase(<<first::utf8>>) <> rest
      end)
    end
  end
end
