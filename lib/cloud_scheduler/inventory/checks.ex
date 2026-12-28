defmodule CloudScheduler.Inventory.Checks do
  @moduledoc """
  Reads whole accounts at once when someone asks, with new credentials for their roles.

  Every page shares this, so an account that is being checked isn't checked twice at the
  same time, and a check goes on when the page that asked for it is closed. Everyone
  hears `:inventory_changed` when one starts and when it ends.
  """

  use GenServer

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.Poller

  def start_link(_opts), do: GenServer.start_link(__MODULE__, nil, name: __MODULE__)

  @doc "Checks these accounts side by side, apart from any that are being checked now."
  def start(accounts), do: GenServer.call(__MODULE__, {:start, accounts, []})

  @doc "The same, but one that is being checked now is checked again after that, as it is then."
  def start(accounts, :again) do
    GenServer.call(__MODULE__, {:start, accounts, Enum.map(accounts, & &1.id)})
  end

  @doc "The IDs of the accounts that are being checked now."
  def running, do: GenServer.call(__MODULE__, :running)

  @doc "The IDs of the accounts whose last check went wrong in the app, so nobody knows."
  def broken, do: GenServer.call(__MODULE__, :broken)

  @impl true
  def init(nil), do: {:ok, %{running: %{}, broken: [], again: []}}

  @impl true
  def handle_call(:running, _from, state), do: {:reply, Map.values(state.running), state}
  def handle_call(:broken, _from, state), do: {:reply, state.broken, state}

  def handle_call({:start, accounts, again}, _from, state) do
    again = Enum.filter(again, &(&1 in Map.values(state.running)))
    {:reply, :ok, begin(accounts, %{state | again: Enum.uniq(state.again ++ again)})}
  end

  defp begin(accounts, state) do
    running = Map.values(state.running)

    started =
      for account <- accounts, account.id not in running, into: %{} do
        task =
          Task.Supervisor.async_nolink(CloudScheduler.TaskSupervisor, fn ->
            Poller.check(account)
          end)

        {task.ref, account.id}
      end

    Inventory.broadcast_change()
    broken = state.broken -- Map.values(started)
    %{state | running: Map.merge(state.running, started), broken: broken}
  end

  @impl true
  def handle_info({ref, _result}, state) when is_reference(ref) do
    Process.demonitor(ref, [:flush])
    {_id, state} = ended(state, ref)
    {:noreply, state}
  end

  def handle_info({:DOWN, ref, :process, _pid, _reason}, state) do
    # Before the next one starts, which clears it.
    state = %{state | broken: [state.running[ref] | state.broken]}
    {_id, state} = ended(state, ref)
    {:noreply, state}
  end

  # Whoever hears the news and asks what is running is answered after this.
  defp ended(state, ref) do
    Inventory.broadcast_change()
    {id, running} = Map.pop(state.running, ref)
    state = %{state | running: running}

    if id in state.again do
      # It can have been switched off meanwhile.
      accounts = Enum.filter([Inventory.get_account!(id)], &(&1.status == :on))
      {id, begin(accounts, %{state | again: state.again -- [id]})}
    else
      {id, state}
    end
  end
end
