defmodule CloudScheduler.AWS.SQSEventSource do
  @moduledoc """
  EventBridge events from an SQS queue, read with the app's own role. A queue is
  named by its URL.
  """
  @behaviour CloudScheduler.EventSource

  require Logger

  alias CloudScheduler.AWS.{Reply, Session}
  alias CloudScheduler.EventSource.Event

  # SQS holds the request open until something arrives, for 20 seconds at most.
  @wait_seconds 20
  @receive_options [receive_timeout: 30_000]

  @impl true
  def receive_events(queue) do
    input = %{
      "QueueUrl" => queue,
      "MaxNumberOfMessages" => 10,
      "WaitTimeSeconds" => @wait_seconds
    }

    with {:ok, client} <- client(queue),
         {:ok, body, _response} <- AWS.SQS.receive_message(client, input, @receive_options) do
      {:ok, Enum.flat_map(body["Messages"] || [], &event(queue, &1))}
    else
      {:error, error} -> {:error, Reply.error(error)}
    end
  end

  @impl true
  def delete_event(queue, %Event{receipt: receipt}), do: delete(queue, receipt)

  defp delete(queue, receipt) do
    input = %{"QueueUrl" => queue, "ReceiptHandle" => receipt}

    with {:ok, client} <- client(queue),
         {:ok, _body, _response} <- AWS.SQS.delete_message(client, input, []) do
      :ok
    else
      {:error, error} -> {:error, Reply.error(error)}
    end
  end

  defp client(queue) do
    case Regex.run(~r"^https://sqs\.([a-z0-9-]+)\.", queue) do
      [_, region] -> Session.for_app(region)
      nil -> {:error, "#{queue} isn't an SQS queue URL"}
    end
  end

  defp event(queue, %{"Body" => body, "ReceiptHandle" => receipt}) do
    with {:ok, message} <- Jason.decode(body),
         {:ok, kind, instance_id} <- subject(message),
         {:ok, at, _offset} <- DateTime.from_iso8601(message["time"]) do
      [
        %Event{
          receipt: receipt,
          kind: kind,
          account_ref: message["account"],
          region: message["region"],
          instance_id: instance_id,
          at: at
        }
      ]
    else
      # It would come back for ever otherwise.
      _ ->
        Logger.warning("Dropped a message that isn't about an instance: #{inspect(body)}")
        delete(queue, receipt)
        []
    end
  end

  defp subject(%{
         "detail-type" => "EC2 Instance State-change Notification",
         "detail" => %{"instance-id" => id}
       }),
       do: {:ok, :state_change, id}

  defp subject(%{"detail-type" => "Tag Change on Resource", "resources" => [arn | _]}) do
    case Regex.run(~r"^arn:aws[a-z-]*:ec2:.*:instance/(i-[0-9a-f]+)$", arn) do
      [_, id] -> {:ok, :tag_change, id}
      nil -> :error
    end
  end

  defp subject(_message), do: :error
end
