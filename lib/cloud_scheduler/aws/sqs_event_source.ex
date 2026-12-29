defmodule CloudScheduler.AWS.SQSEventSource do
  @moduledoc """
  EventBridge events from an SQS queue, read with the role of the account it belongs
  to, or with the app's own if it is a central one.
  """
  @behaviour CloudScheduler.EventSource

  alias CloudScheduler.AWS.{Reply, Session}
  alias CloudScheduler.EventSource.{Event, Queue}

  # SQS holds the request open until something arrives, for 20 seconds at most.
  @wait_seconds 20
  @receive_options [receive_timeout: 30_000]

  @impl true
  def receive_events(queue) do
    options = %{"MaxNumberOfMessages" => 10, "WaitTimeSeconds" => @wait_seconds}

    with {:ok, messages} <- receive_messages(queue, options),
         do: {:ok, Enum.map(messages, &event/1)}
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
  def delete_event(queue, %Event{receipt: receipt}) do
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

  defp event(%{"Body" => body, "ReceiptHandle" => receipt} = message) do
    event = %Event{
      receipt: receipt,
      message_id: message["MessageId"] || receipt,
      kind: :other
    }

    case Jason.decode(body) do
      {:ok, %{} = content} -> read(event, content)
      _ -> %{event | detail: "Not a message from EventBridge"}
    end
  end

  defp read(event, content) do
    event = %{
      event
      | account_ref: text(content["account"]),
        region: text(content["region"]),
        at: time(content["time"])
    }

    case subject(content) do
      {kind, id, detail}
      when event.at != nil and event.account_ref != nil and event.region != nil ->
        %{event | kind: kind, instance_id: id, detail: detail}

      _other ->
        %{event | detail: text(content["detail-type"]) || "Not a message from EventBridge"}
    end
  end

  defp text(value), do: if(is_binary(value), do: value)

  defp time(value) do
    with true <- is_binary(value), {:ok, at, _offset} <- DateTime.from_iso8601(value) do
      # As the database keeps times.
      %{at | microsecond: {elem(at.microsecond, 0), 6}}
    else
      _ -> nil
    end
  end

  defp subject(%{
         "detail-type" => "EC2 Instance State-change Notification",
         "detail" => %{"instance-id" => id} = detail
       })
       when is_binary(id),
       do: {:state_change, id, text(detail["state"])}

  defp subject(%{"detail-type" => "Tag Change on Resource", "resources" => [arn | _]} = content)
       when is_binary(arn) do
    case Regex.run(~r"^arn:aws[a-z-]*:ec2:.*:instance/(i-[0-9a-f]+)$", arn) do
      [_, id] -> {:tag_change, id, changed_tags(content["detail"])}
      nil -> nil
    end
  end

  defp subject(_content), do: nil

  defp changed_tags(%{"changed-tag-keys" => [_ | _] = keys}),
    do: keys |> Enum.filter(&is_binary/1) |> Enum.join(", ")

  defp changed_tags(_detail), do: nil
end
