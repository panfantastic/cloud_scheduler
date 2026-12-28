defmodule CloudScheduler.AccountWorkers do
  @moduledoc """
  Keeps one `CloudScheduler.AccountWorker` running for each account that is on, side by
  side. One that is added, removed, or switched off or on counts without a restart.
  """

  use Supervisor

  alias CloudScheduler.AccountWorker

  @registry __MODULE__.Registry
  @workers __MODULE__.Workers

  def start_link(opts), do: Supervisor.start_link(__MODULE__, opts, name: __MODULE__)

  @impl true
  def init(opts) do
    Supervisor.init(
      [
        {Registry, keys: :unique, name: @registry},
        {DynamicSupervisor, name: @workers},
        {__MODULE__.Keeper, opts}
      ],
      strategy: :rest_for_one
    )
  end

  @doc "The process of each account that has one now, by the account's ID."
  def running do
    @registry
    |> Registry.select([{{:"$1", :"$2", :_}, [], [{{:"$1", :"$2"}}]}])
    |> Enum.filter(fn {_id, pid} -> Process.alive?(pid) end)
    |> Map.new()
  end

  def name(account_id), do: {:via, Registry, {@registry, account_id}}

  @doc false
  def start(account_id, opts),
    do: DynamicSupervisor.start_child(@workers, {AccountWorker, [account_id: account_id] ++ opts})

  @doc false
  # In a process of its own, because one that waits for AWS can take a while to end.
  def stop(pid) do
    Task.Supervisor.start_child(CloudScheduler.TaskSupervisor, fn ->
      Supervisor.stop(pid, :shutdown)
    end)
  end

  defmodule Keeper do
    @moduledoc "Starts and stops the workers as the accounts change."
    use GenServer

    require Logger

    alias CloudScheduler.{AccountWorkers, Inventory}

    def start_link(opts), do: GenServer.start_link(__MODULE__, opts)

    @impl true
    def init(opts) do
      # So that it finishes a query when it is stopped.
      Process.flag(:trap_exit, true)
      Inventory.subscribe()
      # Those that were there before this process was restarted.
      for {_id, pid} <- AccountWorkers.running(), do: Process.monitor(pid)

      # An account that keeps crashing is tried again this often, and holds up nobody else.
      {again, opts} = Keyword.pop(opts, :again, :timer.seconds(5))
      {:ok, %{opts: opts, again: again, ending: MapSet.new()}, {:continue, :look}}
    end

    @impl true
    def handle_continue(:look, state), do: {:noreply, look(state)}

    @impl true
    def handle_info(:look, state), do: {:noreply, look(state)}

    def handle_info(:inventory_changed, state) do
      skip_repeats()
      {:noreply, look(state)}
    end

    def handle_info({:DOWN, _ref, :process, pid, _reason}, %{ending: ending} = state) do
      # Its account may have been switched on again meanwhile.
      wait = if pid in ending, do: 0, else: state.again
      Process.send_after(self(), :look, wait)
      {:noreply, %{state | ending: MapSet.delete(ending, pid)}}
    end

    defp look(state) do
      wanted = MapSet.new(Inventory.list_accounts!(), & &1.id)
      running = AccountWorkers.running()

      for id <- wanted, not is_map_key(running, id) do
        with {:ok, pid} <- AccountWorkers.start(id, state.opts), do: Process.monitor(pid)
      end

      over = for {id, pid} <- running, id not in wanted, pid not in state.ending, do: pid
      Enum.each(over, &AccountWorkers.stop/1)
      %{state | ending: MapSet.union(state.ending, MapSet.new(over))}
    catch
      # The workers go on as they are.
      kind, reason ->
        Logger.error(
          "Can't tell which accounts are on: " <> Exception.format(kind, reason, __STACKTRACE__)
        )

        Process.send_after(self(), :look, state.again)
        state
    end

    defp skip_repeats do
      receive do
        :inventory_changed -> skip_repeats()
      after
        0 -> :ok
      end
    end
  end
end
