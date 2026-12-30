defmodule CloudScheduler.Inventory.AccountSwitch do
  @moduledoc """
  Switches an account off and on, and removes it.

  In an account that isn't on, the app does nothing at all: it reads, starts, stops and
  warns about nothing. Runs that were open are ended here, and the instances stay as they
  are. Nothing is deleted here, so a removed account that is added again has its schedules back,
  and the history that `CloudScheduler.Scheduling.History` hasn't tidied away by then.
  """

  alias CloudScheduler.{Clock, Inventory, Repo, Scheduling}
  alias CloudScheduler.Inventory.Checks
  alias CloudScheduler.Scheduling.Transitions

  @doc "The instances that the app would stop, by name. Without it nothing will."
  def due_to_stop(account) do
    account
    |> open_runs()
    |> Enum.filter(&(&1.stop_mode == :at and &1.status != :stopping))
    |> Enum.map(& &1.instance)
    |> Enum.sort_by(&(&1.name || &1.external_id))
  end

  @doc "Each returns the account as it is then. One that was removed meanwhile stays so."
  def off(account), do: leave(account, :off)
  def remove(account), do: leave(account, :removed)

  @doc "Switches it on and reads it. Try its access first, with `AccessCheck`."
  def on(account) do
    account = Inventory.set_account_status!(account, :on)
    Checks.start([account], :again)
    account
  end

  # In one transaction, so that a reading that comes in just then can't open a new run.
  defp leave(account, status) do
    {:ok, account} =
      Repo.transaction(fn ->
        account = leave_as(Inventory.get_account!(account.id), status)

        for run <- open_runs(account),
            do: Transitions.finish(run, run.instance, :account_off, Clock.now())

        account
      end)

    Inventory.broadcast_change()
    account
  end

  defp leave_as(%{status: :removed} = account, _status), do: account

  # Everyone hears of it once all of this is saved.
  defp leave_as(account, status) do
    {account, _news} =
      Inventory.set_account_status!(account, status, return_notifications?: true)

    account
  end

  defp open_runs(account),
    do: Scheduling.list_open_runs_in_account!(account.id, load: [:instance])
end
