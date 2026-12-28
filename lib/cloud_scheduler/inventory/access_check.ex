defmodule CloudScheduler.Inventory.AccessCheck do
  @moduledoc """
  Tries an account's values with AWS before they are saved. It stores nothing.

  An edit is only checked as far as it changes what the app reaches, so that an account
  that is broken already can still be renamed, or have a region or its queue taken away.
  """

  alias CloudScheduler.{EventSource, Provider}
  alias CloudScheduler.Inventory.EventQueues

  @concurrency 8
  @timeout :timer.seconds(45)
  @identity [:account_ref, :role_arn, :sts_external_id]

  @doc """
  Checks `typed`, a map of an account's values, against the account as it is now, or nil
  for a new one. Returns `:ok`, or what is wrong and what to do, a line for each problem.
  """
  def run(account, typed) do
    moved? = account == nil or Map.take(account, @identity) != Map.take(typed, @identity)
    if moved?, do: Provider.renew_credentials(typed)
    regions = if moved?, do: typed.regions, else: typed.regions -- account.regions

    with :ok <- check_regions(typed, Enum.uniq(regions)) do
      # With a new role, a queue that it can't read yet is only an error for its region.
      if typed.event_queue_name not in [nil, account && account.event_queue_name],
        do: check_queue(typed),
        else: :ok
    end
  end

  defp check_regions(typed, regions) do
    case failures(regions, &Provider.list_instances(typed, &1)) do
      [] ->
        :ok

      failures ->
        {:error,
         for {error, regions} <- by_error(failures) do
           "Can't read #{Enum.join(regions, ", ")}: #{error}. #{advice(error)}"
         end}
    end
  end

  defp advice(error) do
    cond do
      error =~ "no AWS credentials" or error =~ "ExpiredToken" ->
        "Sign the app in to AWS, or give its machine a role, and save again."

      error =~ "too long" or error =~ "Can't reach AWS" ->
        "Check the region's name and the app's connection, and save again."

      true ->
        "Check the role's ARN, external ID and permissions, and save again."
    end
  end

  # Some regions may have no queue, and those are polled. None at all is a mistake.
  defp check_queue(typed) do
    queues = EventQueues.of_account(typed)
    failures = failures(queues, &EventSource.check/1)

    if length(failures) < length(queues) do
      :ok
    else
      {:error,
       for {error, queues} <- by_error(failures) do
         regions = Enum.map_join(queues, ", ", & &1.region)

         "Can't read the event queue #{typed.event_queue_name} in #{regions}: #{error}. " <>
           "Check its name and the role's permissions, or leave it empty for polling only."
       end}
    end
  end

  defp failures(things, check) do
    things
    |> Task.async_stream(check,
      max_concurrency: @concurrency,
      timeout: @timeout,
      on_timeout: :kill_task
    )
    |> Enum.zip(things)
    |> Enum.flat_map(fn
      {{:ok, {:error, error}}, thing} -> [{String.trim_trailing(to_string(error), "."), thing}]
      {{:exit, _timeout}, thing} -> [{"AWS took too long to answer", thing}]
      {{:ok, _worked}, _thing} -> []
    end)
  end

  # In the order that they were found.
  defp by_error(failures) do
    for error <- failures |> Enum.map(&elem(&1, 0)) |> Enum.uniq(),
        do: {error, for({^error, thing} <- failures, do: thing)}
  end
end
