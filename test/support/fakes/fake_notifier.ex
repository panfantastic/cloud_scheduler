defmodule CloudScheduler.FakeNotifier do
  @moduledoc """
  Records every message instead of sending it, and can be told to fail or never to
  answer. In development the messages show in the log.
  """
  @behaviour CloudScheduler.Notifier

  use Agent

  alias CloudScheduler.Notifier.Message

  require Logger

  @empty %{attempts: [], error: nil, fails?: nil}

  def start_link(_opts), do: Agent.start_link(fn -> @empty end, name: __MODULE__)
  def reset, do: Agent.update(__MODULE__, fn _ -> @empty end)

  @doc "Makes every message fail until `recover/0`, or those whose target `fails?` picks."
  # `{:busy, ms, error}` is what Slack says when there are too many.
  def fail(error, fails? \\ fn _target -> true end),
    do: Agent.update(__MODULE__, &%{&1 | error: error, fails?: fails?})

  @doc "Makes every message wait for ever, until `recover/0`."
  def hang, do: fail(:hang)

  def recover, do: Agent.update(__MODULE__, &%{&1 | error: nil})

  @doc "Messages that were delivered, oldest first."
  def messages, do: for(%{result: :ok} = attempt <- attempts(), do: attempt)

  @doc "Every message, delivered or not, oldest first, with its `result`."
  def attempts, do: Agent.get(__MODULE__, &Enum.reverse(&1.attempts))

  @impl true
  def find(who) do
    state = Agent.get(__MODULE__, & &1)

    if state.error && state.fails?.({:find, who}),
      do: {:error, state.error},
      else:
        {:ok, %{id: "U-" <> who, name: who |> String.split("@") |> hd() |> String.capitalize()}}
  end

  defp failure({:busy, _ms, _error} = busy), do: busy
  defp failure(error), do: {:error, error}

  @impl true
  def notify(target, message) do
    at = CloudScheduler.Clock.now()

    result =
      Agent.get_and_update(__MODULE__, fn state ->
        result = if state.error && state.fails?.(target), do: failure(state.error), else: :ok
        attempt = %{target: target, message: message, at: at, result: result}
        {result, %{state | attempts: [attempt | state.attempts]}}
      end)

    Logger.info("Slack message to #{inspect(target)}: #{Message.to_text(message)}")
    if result == {:error, :hang}, do: Process.sleep(:infinity), else: result
  end
end
