defmodule CloudScheduler.Batch do
  @moduledoc """
  Does work that calls the cloud for several instances side by side, so that one
  slow account doesn't hold up the others, nor what the pages show of them. One that
  goes wrong is logged.
  """

  require Logger

  alias CloudScheduler.Inventory

  @concurrency 8

  def each(items, _fun) when items == [] or items == %{}, do: :ok

  def each(items, fun) do
    items
    |> Task.async_stream(&safely(&1, fun),
      max_concurrency: @concurrency,
      ordered: false,
      timeout: :timer.minutes(2),
      on_timeout: :kill_task
    )
    |> Stream.run()
  end

  defp safely(item, fun) do
    fun.(item)
    Inventory.broadcast_change()
  catch
    kind, reason ->
      Logger.error("Work failed: " <> Exception.format(kind, reason, __STACKTRACE__))
  end
end
