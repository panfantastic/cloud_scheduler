defmodule CloudScheduler.Inventory.PowerState do
  @moduledoc """
  The state to show for an instance that has its open run and power actions loaded. AWS can
  accept a start or stop and still report the old state for a while.
  """

  def shown(%{open_run: run, observed_state: observed}) do
    cond do
      observed == :stopped and run != nil and run.status == :starting and accepted?(run, :start) ->
        :pending

      observed == :running and run != nil and run.status == :stopping and accepted?(run, :stop) ->
        :stopping

      true ->
        observed
    end
  end

  def accepted?(run, action),
    do: Enum.any?(run.power_actions, &(&1.action == action and &1.status == :sent and !&1.error))
end
