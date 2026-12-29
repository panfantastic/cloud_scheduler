defmodule CloudScheduler.FakeEventSource do
  @moduledoc """
  Queues held in memory, by ARN. Tests decide what arrives, in what order and how often,
  and can hold everything back.
  """
  @behaviour CloudScheduler.EventSource

  use Agent

  alias CloudScheduler.EventSource.{Event, Queue}

  @empty %{queues: %{}, withheld?: false, errors: %{}, next_receipt: 1}

  def start_link(_opts), do: Agent.start_link(fn -> @empty end, name: __MODULE__)
  def reset, do: Agent.update(__MODULE__, fn _ -> @empty end)

  @doc "Builds an event, by default a state change now."
  def event(account_ref, region, instance_id, opts \\ []) do
    %Event{
      receipt: "not sent",
      message_id: "not sent",
      detail: opts[:detail],
      kind: Keyword.get(opts, :kind, :state_change),
      account_ref: account_ref,
      region: region,
      instance_id: instance_id,
      at: Keyword.get_lazy(opts, :at, &CloudScheduler.Clock.now/0)
    }
  end

  @doc """
  Puts events on a queue in the order given. Give one twice to repeat it. Each
  copy gets its own receipt.
  """
  def send_events(queue, events) do
    Agent.update(__MODULE__, fn state ->
      {events, next} =
        Enum.map_reduce(events, state.next_receipt, fn event, n ->
          {%{event | receipt: "receipt-#{n}", message_id: "message-#{n}"}, n + 1}
        end)

      queues = Map.update(state.queues, queue, events, &(&1 ++ events))
      %{state | queues: queues, next_receipt: next}
    end)
  end

  @doc "Holds back every event until `release/0`."
  def withhold, do: Agent.update(__MODULE__, &%{&1 | withheld?: true})
  def release, do: Agent.update(__MODULE__, &%{&1 | withheld?: false})

  @doc "Makes every read of one queue, or of them all, fail until `recover/0`."
  def fail(error, queue \\ :every),
    do: Agent.update(__MODULE__, &put_in(&1.errors[queue], error))

  @doc "Makes every delete fail until `recover/0`."
  def fail_deletes(error), do: fail(error, :deletes)

  def recover, do: Agent.update(__MODULE__, &%{&1 | errors: %{}})

  @impl true
  def receive_events(%Queue{arn: queue}) do
    __MODULE__
    |> Agent.get(fn state ->
      error = state.errors[queue] || state.errors[:every]

      cond do
        error -> {:error, error}
        state.withheld? -> {:ok, []}
        true -> {:ok, Map.get(state.queues, queue, [])}
      end
    end)
    |> case do
      {:error, :exit} -> exit(:the_library_exited)
      answer -> answer
    end
  end

  @impl true
  def check(queue) do
    with {:ok, _events} <- receive_events(queue), do: :ok
  end

  @impl true
  def delete_event(%Queue{arn: queue}, %Event{receipt: receipt}) do
    Agent.get_and_update(__MODULE__, fn
      %{errors: %{deletes: error}} = state ->
        {{:error, error}, state}

      state ->
        queues =
          Map.update(state.queues, queue, [], fn events ->
            Enum.reject(events, &(&1.receipt == receipt))
          end)

        {:ok, %{state | queues: queues}}
    end)
  end
end
