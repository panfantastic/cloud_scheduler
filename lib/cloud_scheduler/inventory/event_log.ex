defmodule CloudScheduler.Inventory.EventLog do
  @moduledoc """
  What arrived in the event queues, for each account, and what the app found by itself. A
  message that is delivered again stays one line, and the line counts how often it came.
  """

  require Ash.Query
  require Logger

  alias CloudScheduler.{Clock, Inventory, Repo, Settings}
  alias CloudScheduler.Inventory.EventRecord

  # The words come from outside, and a message can be up to a megabyte.
  @longest 500

  @doc "Notes one message. `outcome` is `:read`, `:ignored` or `:failed`, and `note` says more."
  @spec record(map(), CloudScheduler.EventSource.Event.t(), atom(), String.t()) :: :ok | :error
  def record(account, event, outcome, note) do
    now = Clock.now()
    result = %{last_received_at: now, outcome: outcome, note: short(note)}

    write = fn ->
      case Inventory.get_event_record!(account.id, event.message_id) do
        nil ->
          Inventory.create_event_record(
            Map.merge(result, %{
              account_id: account.id,
              message_id: event.message_id,
              kind: event.kind,
              region: short(event.region),
              instance_id: short(event.instance_id),
              detail: short(event.detail),
              happened_at: event.at,
              received_at: now
            })
          )

        record ->
          Inventory.event_came_again(record, result)
      end
    end

    write(write)
  end

  @doc "Notes what a poll found, or the app when it looked at an instance by itself."
  def record_difference(account, source, line) do
    write(fn ->
      Inventory.create_event_record(
        Map.merge(line, %{
          account_id: account.id,
          message_id: Ash.UUID.generate(),
          source: source,
          last_received_at: line.received_at,
          outcome: :read
        })
      )
    end)
  end

  defp write(fun) do
    case Repo.transact(fun) do
      {:ok, _record} -> :ok
      {:error, error} -> failed(error)
    end
  rescue
    error -> failed(error)
  end

  # The event itself has been handled, and the others mustn't wait for its line.
  defp failed(error) do
    Logger.error("Can't write to the event log: " <> Exception.message(error))
    :error
  end

  defp short(nil), do: nil
  defp short(text), do: String.slice(text, 0, @longest)

  @doc "Removes the lines whose message last came too long ago."
  def tidy do
    old = DateTime.shift(Clock.now(), day: -Settings.event_log_days())

    EventRecord
    |> Ash.Query.filter(last_received_at < ^old)
    |> Ash.bulk_destroy!(:destroy, %{}, strategy: [:atomic, :atomic_batches, :stream])

    :ok
  end

  @doc "How many messages first came after the one with this ID."
  def count_after(account_id, id) do
    EventRecord |> Ash.Query.filter(account_id == ^account_id and id > ^id) |> Ash.count!()
  end

  @doc "Whether any of these has come again since it was read."
  def came_again?(records) do
    seen = Map.new(records, &{&1.id, &1.deliveries})

    EventRecord
    |> Ash.Query.filter(id in ^Map.keys(seen))
    |> Ash.read!()
    |> Enum.any?(&(&1.deliveries != seen[&1.id]))
  end
end
