defmodule CloudScheduler.Accounts.User do
  @moduledoc """
  Someone who has used the app. There is no password: oauth2-proxy signs people
  in, and a user is created the first time their email arrives.
  """

  use Ash.Resource,
    otp_app: :cloud_scheduler,
    domain: CloudScheduler.Accounts,
    data_layer: AshSqlite.DataLayer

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
    attribute :last_seen_at, :utc_datetime_usec, allow_nil?: false
  end

  identities do
    identity :unique_email, [:email]
  end
end
