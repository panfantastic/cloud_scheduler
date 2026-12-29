defmodule CloudScheduler.AWS.EC2Provider do
  @moduledoc "EC2, through each account's own role."
  @behaviour CloudScheduler.Provider

  alias CloudScheduler.AWS.{Reply, Session}
  alias CloudScheduler.Provider.InstanceInfo

  @options [receive_timeout: 15_000]

  @states %{
    "pending" => :pending,
    "running" => :running,
    "stopping" => :stopping,
    "stopped" => :stopped,
    "shutting-down" => :shutting_down,
    "terminated" => :terminated
  }

  @impl true
  def list_instances(account, region) do
    with {:ok, client} <- Session.for_account(account, region) do
      pages(client, region, %{"MaxResults" => 1000}, [])
    end
  end

  @impl true
  def get_instance(%{external_id: id, region: region, account: account}) do
    with {:ok, client} <- Session.for_account(account, region),
         {:ok, reply} <- describe(client, %{"InstanceId" => [id]}) do
      case infos(reply, region) do
        [info] -> {:ok, info}
        [] -> {:error, :not_found}
      end
    end
  end

  @impl true
  def renew_credentials(account), do: Session.renew(account)

  @impl true
  def start(instance), do: power(instance, &AWS.EC2.start_instances/3)

  @impl true
  def stop(instance), do: power(instance, &AWS.EC2.stop_instances/3)

  defp power(%{external_id: id, region: region, account: account}, call) do
    with {:ok, client} <- Session.for_account(account, region),
         {:ok, _body, _response} <- call.(client, %{"InstanceId" => [id]}, @options) do
      :ok
    else
      error -> failure(error)
    end
  end

  defp pages(client, region, input, found) do
    with {:ok, reply} <- describe(client, input) do
      found = [infos(reply, region) | found]

      case reply["nextToken"] do
        token when is_binary(token) and token != "" ->
          pages(client, region, Map.put(input, "NextToken", token), found)

        _ ->
          {:ok, found |> Enum.reverse() |> Enum.concat()}
      end
    end
  end

  defp describe(client, input) do
    case AWS.EC2.describe_instances(client, input, @options) do
      {:ok, body, _response} -> {:ok, body["DescribeInstancesResponse"]}
      error -> failure(error)
    end
  end

  defp failure({:error, error}) do
    if Reply.code(error) == "InvalidInstanceID.NotFound",
      do: {:error, :not_found},
      else: {:error, Reply.error(error)}
  end

  defp infos(reply, region) do
    for reservation <- items(reply["reservationSet"]),
        instance <- items(reservation["instancesSet"]) do
      %InstanceInfo{
        external_id: instance["instanceId"],
        region: region,
        state: Map.fetch!(@states, instance["instanceState"]["name"]),
        instance_type: instance["instanceType"],
        tags: Map.new(items(instance["tagSet"]), &{&1["key"], text(&1["value"])}),
        root_device_type:
          if(instance["rootDeviceType"] == "instance-store", do: :instance_store, else: :ebs),
        spot?: instance["instanceLifecycle"] == "spot"
      }
    end
  end

  # The XML parser gives `:none` for an empty element, a map for one item and a
  # list for several.
  defp items(%{"item" => items}), do: List.wrap(items)
  defp items(_empty), do: []

  defp text(value) when is_binary(value), do: value
  defp text(_empty), do: ""
end
