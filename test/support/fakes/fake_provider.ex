defmodule CloudScheduler.FakeProvider do
  @moduledoc """
  A cloud held in memory. It records every call and can be told to fail, lag or
  change an instance behind the app's back.
  """
  @behaviour CloudScheduler.Provider

  use Agent

  alias CloudScheduler.Clock
  alias CloudScheduler.Provider.InstanceInfo

  @empty %{instances: %{}, calls: [], failures: [], lags: %{}, held: []}

  def start_link(_opts), do: Agent.start_link(fn -> @empty end, name: __MODULE__)
  def reset, do: Agent.update(__MODULE__, fn _ -> @empty end)

  ## Arranging a test

  @doc "Adds an instance. It is stopped unless `attrs` says otherwise."
  def put_instance(account_ref, region, external_id, attrs \\ []) do
    info =
      struct!(
        %InstanceInfo{external_id: external_id, region: region, state: :stopped},
        attrs
      )

    entry = %{account_ref: account_ref, info: info, pending: nil}
    Agent.update(__MODULE__, &put_in(&1.instances[external_id], entry))
  end

  @doc "Changes an instance as if someone had done it outside the app."
  def change_instance(external_id, attrs) do
    Agent.update(__MODULE__, fn state ->
      update_in(state.instances[external_id], fn entry ->
        %{entry | info: struct!(entry.info, attrs), pending: nil}
      end)
    end)
  end

  @doc "Makes the cloud forget an instance."
  def remove_instance(external_id) do
    Agent.update(__MODULE__, fn state ->
      %{state | instances: Map.delete(state.instances, external_id)}
    end)
  end

  @doc """
  `error` can be `:raise` or `:exit`, to fail as a broken library would.

  Fails every call that matches all of `match`, until `recover/0`. Keys are
  `:call`, `:account_ref`, `:region` and `:instance_id`. An empty list fails
  everything.

      fail([call: :stop], "RequestLimitExceeded")
      fail([account_ref: "111111111111"], "AccessDenied")
  """
  def fail(match, error) do
    Agent.update(__MODULE__, &%{&1 | failures: [{Map.new(match), error} | &1.failures]})
  end

  def recover, do: Agent.update(__MODULE__, &%{&1 | failures: []})

  @doc """
  Makes accepted starts or stops show up only after some minutes on the fake
  clock, or `:never`.
  """
  def lag(call, minutes) when call in [:start, :stop] do
    Agent.update(__MODULE__, &put_in(&1.lags[call], minutes))
  end

  @doc """
  Makes a call wait for its answer until `release/0`, as when the cloud is slow. With an
  `account_ref`, only in that account.
  """
  def hold(call, account_ref \\ nil),
    do: Agent.update(__MODULE__, &%{&1 | held: [{call, account_ref} | &1.held]})

  def release, do: Agent.update(__MODULE__, &%{&1 | held: []})

  defp wait_while_held(call, account_ref) do
    held = Agent.get(__MODULE__, & &1.held)

    if {call, nil} in held or {call, account_ref} in held do
      Process.sleep(5)
      wait_while_held(call, account_ref)
    end
  end

  ## Checking what the app did

  @doc "Every call so far, oldest first."
  def calls, do: Agent.get(__MODULE__, &Enum.reverse(&1.calls))
  def calls(name), do: Enum.filter(calls(), &(&1.call == name))

  ## The behaviour

  @impl true
  def list_instances(account, region) do
    call(:list_instances, account.account_ref, region, nil, fn state ->
      infos =
        for {_id, entry} <- state.instances,
            entry.account_ref == account.account_ref,
            entry.info.region == region,
            do: entry.info

      {{:ok, infos}, state}
    end)
  end

  @impl true
  def get_instance(instance) do
    call_instance(:get_instance, instance, fn entry, state -> {{:ok, entry.info}, state} end)
  end

  @impl true
  def renew_credentials(account),
    do: call(:renew_credentials, account.account_ref, nil, nil, &{:ok, &1})

  @impl true
  def start(instance), do: power(:start, instance, :running)

  @impl true
  def stop(instance), do: power(:stop, instance, :stopped)

  defp power(name, instance, target) do
    now = Clock.now()

    call_instance(name, instance, fn entry, state ->
      entry =
        case Map.get(state.lags, name, 0) do
          0 -> %{entry | info: %{entry.info | state: target}, pending: nil}
          :never -> entry
          # Asking again doesn't make the cloud start over.
          _ when is_tuple(entry.pending) and elem(entry.pending, 0) == target -> entry
          minutes -> %{entry | pending: {target, DateTime.add(now, minutes, :minute)}}
        end

      {:ok, put_in(state.instances[entry.info.external_id], entry)}
    end)
  end

  defp call_instance(name, instance, fun) do
    %{external_id: id, region: region, account: %{account_ref: account_ref}} = instance

    call(name, account_ref, region, id, fn state ->
      case state.instances[id] do
        # Another account's role can't see the instance.
        %{account_ref: ^account_ref, info: %{region: ^region}} = entry -> fun.(entry, state)
        _ -> {{:error, :not_found}, state}
      end
    end)
  end

  defp call(name, account_ref, region, instance_id, fun) do
    wait_while_held(name, account_ref)
    now = Clock.now()

    record = %{
      call: name,
      account_ref: account_ref,
      region: region,
      instance_id: instance_id,
      at: now
    }

    __MODULE__
    |> Agent.get_and_update(fn state ->
      state = settle(%{state | calls: [record | state.calls]}, now)

      case Enum.find(state.failures, fn {match, _} ->
             Map.take(record, Map.keys(match)) == match
           end) do
        {_match, error} -> {{:error, error}, state}
        nil -> fun.(state)
      end
    end)
    |> case do
      {:error, :raise} -> raise "the library broke"
      {:error, :exit} -> exit(:the_library_exited)
      answer -> answer
    end
  end

  # Applies the starts and stops whose lag has passed.
  defp settle(state, now) do
    instances =
      Map.new(state.instances, fn
        {id, %{pending: {target, at}} = entry} ->
          if DateTime.before?(now, at),
            do: {id, entry},
            else: {id, %{entry | info: %{entry.info | state: target}, pending: nil}}

        other ->
          other
      end)

    %{state | instances: instances}
  end
end
