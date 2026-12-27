defmodule CloudScheduler.Operations do
  @moduledoc """
  Starts and stops waiting to be sent, and the record of everything done to a run.
  `CloudScheduler.Operations.Delivery` does the sending.
  """

  use Ash.Domain, otp_app: :cloud_scheduler

  resources do
    resource CloudScheduler.Operations.PowerAction do
      define :get_action, action: :read, get_by: [:id]
      define :list_open_actions, action: :open
      define :create_action, action: :create
      define :update_action, action: :update
    end
  end
end
