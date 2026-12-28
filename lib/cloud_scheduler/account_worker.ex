defmodule CloudScheduler.AccountWorker do
  @moduledoc """
  Everything the app does for one account by itself, in processes of its own: it polls and
  warns, starts and stops what is due, and listens to the account's queues. An account
  that is slow, or that crashes, has no effect on the others.

  `CloudScheduler.AccountWorkers` starts one for each account that is on.
  """

  use Supervisor, restart: :temporary

  alias CloudScheduler.{AccountWorkers, Tick, Ticker}
  alias CloudScheduler.Inventory.EventListeners

  def start_link(opts) do
    id = Keyword.fetch!(opts, :account_id)
    Supervisor.start_link(__MODULE__, opts, name: AccountWorkers.name(id))
  end

  @impl true
  def init(opts) do
    {id, opts} = Keyword.pop!(opts, :account_id)

    watch = [id: :watch, start: fn -> Tick.start(id) end, tick: fn -> Tick.watch(id) end]

    look = [
      id: :look,
      tick: fn -> Tick.look(id) end,
      next: &Ticker.until_next_look(&1, id)
    ]

    # Polling and starting or stopping don't wait for each other either.
    Supervisor.init(
      [{Ticker, watch ++ opts}, {Ticker, look ++ opts}, {EventListeners, of: id}],
      strategy: :one_for_one
    )
  end
end
