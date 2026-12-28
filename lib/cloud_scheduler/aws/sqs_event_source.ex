defmodule CloudScheduler.AWS.SQSEventSource do
  @moduledoc """
  EventBridge events from an SQS queue, read with the role of the account it belongs
  to, or with the app's own if it is a central one.
  """
  @behaviour CloudScheduler.EventSource

  require Logger

  alias CloudScheduler.AWS.{Reply, Session}
  alias CloudScheduler.EventSource.{Event, Queue}

  # SQS holds the request open until something arrives, for 20 seconds at most.
  @wait_seconds 20
  @receive_options [receive_timeout: 30_000]

  @impl true
  def receive_events(queue) do
    options = %{"MaxNumberOfMessages" => 10, "WaitTimeSeconds" => @wait_seconds}

    with {:ok, messages} <- receive_messages(queue, options),
         do: {:ok, Enum.flat_map(messages, &event(queue, &1))}
  end

  # Whatever this receives is there again at once for the listener.
  @impl true
  def check(queue) do
    options = %{"MaxNumberOfMessages" => 1, "WaitTimeSeconds" => 0, "VisibilityTimeout" => 0}
    with {:ok, _messages} <- receive_messages(queue, options), do: :ok
  end

  defp receive_messages(queue, options) do
    with {:ok, client, url} <- client(queue),
         input = Map.put(options, "QueueUrl", url),
         {:ok, body, _response} <- AWS.SQS.receive_message(client, input, @receive_options) do
      {:ok, body["Messages"] || []}
    else
      {:error, error} -> {:error, Reply.error(error)}
    end
  end

  @impl true
  def delete_event(queue, %Event{receipt: receipt}), do: delete(queue, receipt)

  defp delete(queue, receipt) do
    with {:ok, client, url} <- client(queue),
         input = %{"QueueUrl" => url, "ReceiptHandle" => receipt},
         {:ok, _body, _response} <- AWS.SQS.delete_message(client, input, []) do
      :ok
    else
      {:error, error} -> {:error, Reply.error(error)}
    end
  end

  # SQS itself takes only a URL.
  defp client(%Queue{arn: arn, account: account}) do
    with ["arn", _partition, "sqs", region, owner, name] <- String.split(arn, ":"),
         {:ok, client} <- session(account, region) do
      {:ok, client, "https://sqs.#{region}.amazonaws.com/#{owner}/#{name}"}
    else
      {:error, error} -> {:error, error}
      _ -> {:error, "#{arn} isn't an SQS queue's ARN"}
    end
  end

  defp session(nil, region), do: Session.for_app(region)
  defp session(account, region), do: Session.for_account(account, region)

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
