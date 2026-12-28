defmodule CloudScheduler.Inventory.EventQueues do
  @moduledoc """
  Which queues there are to listen to: one in each region of every account that has a
  queue name, and any central ones from the settings.
  """

  alias CloudScheduler.EventSource.Queue
  alias CloudScheduler.{Inventory, Settings}

  def all do
    central() ++ Enum.flat_map(Inventory.list_accounts!(), &of_account/1)
  end

  @doc "The queue with its account as it is now, or nil if nobody wants it read any more."
  def current(%Queue{account: nil} = queue), do: queue

  def current(%Queue{account: account, arn: arn}) do
    Inventory.get_account!(account.id, load: [:region_statuses])
    |> of_account()
    |> Enum.find(&(&1.arn == arn))
  end

  defp central, do: Enum.map(Settings.event_queue_arns(), &%Queue{arn: &1})

  @doc "An account's own queues. It can be one that isn't saved yet."
  def of_account(%{event_queue_name: nil}), do: []
  def of_account(%{status: status}) when status != :on, do: []

  def of_account(account) do
    # The role's ARN has the partition, such as "aws" or "aws-us-gov".
    [_arn, partition | _] = String.split(account.role_arn, ":")

    for region <- Enum.uniq(account.regions) do
      %Queue{
        arn: "arn:#{partition}:sqs:#{region}:#{account.account_ref}:#{account.event_queue_name}",
        account: account,
        region: region
      }
    end
  end
end
