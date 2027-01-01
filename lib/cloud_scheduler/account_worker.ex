defmodule CloudScheduler.AccountWorker do
  @moduledoc """
  Everything the app does for one account by itself, in processes of its own: it polls,
  starts and stops what is due, warns about it, and listens to the account's queues. An account
  that is slow, or that crashes, has no effect on the others.

  `CloudScheduler.AccountWorkers` starts one for each account that is on.
  """

  use Supervisor, restart: :temporary

  alias CloudScheduler.{AccountWorkers, Settings, Tick, Ticker}
  alias CloudScheduler.Inventory.EventListeners

  def start_link(opts) do
    id = Keyword.fetch!(opts, :account_id)
    Supervisor.start_link(__MODULE__, opts, name: AccountWorkers.name(id))
  end

  @impl true
  def init(opts) do
    {id, opts} = Keyword.pop!(opts, :account_id)

    polled = :atomics.new(1, [])

    first_poll = fn ->
      Tick.start(id)
      :atomics.put(polled, 1, 1)
    end

    watch = [id: :watch, start: first_poll, tick: fn -> Tick.watch(id) end]

    warn = [
      id: :warn,
      start: fn -> wait_for(polled, Settings.first_poll_limit_ms()) end,
      tick: fn -> Tick.warn(id) end,
      next: &Ticker.until_next_warning(&1, id)
    ]

    look = [
      id: :look,
      tick: fn -> Tick.look(id) end,
      next: &Ticker.until_next_look(&1, id)
    ]

    # These don't wait for each other either. A slow AWS would make an alert late.
    Supervisor.init(
      [
        {Ticker, watch ++ opts},
        {Ticker, look ++ opts},
        {Ticker, warn ++ opts},
        {EventListeners, of: id}
      ],
      strategy: :one_for_one
    )
  end

  # Someone may have stopped an instance while the app was off, and then there is nothing to
  # tell. But a slow AWS can't hold up an alert for long.
  defp wait_for(polled, left) do
    if left > 0 and :atomics.get(polled, 1) == 0 do
      Process.sleep(10)
      wait_for(polled, left - 10)
    end
  end
end
