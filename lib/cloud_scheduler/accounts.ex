defmodule CloudScheduler.Accounts do
  @moduledoc "The people who use the app."

  use Ash.Domain, otp_app: :cloud_scheduler

  resources do
    resource CloudScheduler.Accounts.User do
      define :sign_in, args: [:email]
      define :list_users, action: :read
      define :get_user, action: :read, get_by: [:email]
      define :remember_slack, args: [:contact, :slack_user_id, :slack_checked_at]
      define :set_slack
      define :set_warn_minutes, args: [:warn_minutes]
    end
  end
end
