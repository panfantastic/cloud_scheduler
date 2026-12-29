defmodule CloudScheduler.AWS.SQSEventSourceTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.AWS.SQSEventSource
  alias CloudScheduler.FakeAwsHttp
  alias CloudScheduler.Inventory.EventQueues

  @arn "arn:aws:sqs:eu-west-2:333333333333:scheduler"
  @url "https://sqs.eu-west-2.amazonaws.com/333333333333/scheduler"

  defp message(receipt, body), do: %{"ReceiptHandle" => receipt, "Body" => Jason.encode!(body)}

  test "reads state and tag changes, and what else there is, with the app's own role" do
    state = %{
      "detail-type" => "EC2 Instance State-change Notification",
      "account" => "111111111111",
      "region" => "us-east-1",
      "time" => "2026-12-27T15:00:00Z",
      "detail" => %{"instance-id" => "i-0abc", "state" => "running"}
    }

    tag = %{
      "detail-type" => "Tag Change on Resource",
      "account" => "111111111111",
      "region" => "us-east-1",
      "time" => "2026-12-27T15:00:01Z",
      "resources" => ["arn:aws:ec2:us-east-1:111111111111:instance/i-0def"],
      "detail" => %{"changed-tag-keys" => ["InstanceScheduler"]}
    }

    FakeAwsHttp.answer(fn
      %{action: "AmazonSQS.ReceiveMessage"} ->
        messages = [message("a", state), message("b", tag), message("c", %{"hello" => 1})]
        {200, Jason.encode!(%{"Messages" => messages})}

      %{action: "AmazonSQS.DeleteMessage"} ->
        {200, ""}
    end)

    assert {:ok, [first, second, other]} = SQSEventSource.receive_events(queue(@arn))

    assert %{
             kind: :state_change,
             instance_id: "i-0abc",
             account_ref: "111111111111",
             region: "us-east-1",
             detail: "running",
             at: ~U[2026-12-27 15:00:00.000000Z]
           } = first

    assert %{kind: :tag_change, instance_id: "i-0def", detail: "InstanceScheduler"} = second
    # The listener deletes it. It would come back for ever otherwise.
    assert %{kind: :other, detail: "Not a message from EventBridge"} = other
    assert :ok = SQSEventSource.delete_event(queue(@arn), other)
    assert :ok = SQSEventSource.delete_event(queue(@arn), first)

    assert [receive, drop, delete] = FakeAwsHttp.requests()
    assert %{key: "OWN", host: "sqs.eu-west-2.amazonaws.com"} = receive
    assert %{"QueueUrl" => @url, "WaitTimeSeconds" => 20} = receive.input
    assert drop.input["ReceiptHandle"] == "c"
    assert delete.input == %{"QueueUrl" => @url, "ReceiptHandle" => "a"}
  end

  test "an empty queue and a refusal" do
    FakeAwsHttp.answer(fn _ -> {200, "{}"} end)
    assert {:ok, []} = SQSEventSource.receive_events(queue(@arn))

    FakeAwsHttp.answer(fn _ ->
      {400, ~s({"__type":"com.amazonaws.sqs#QueueDoesNotExist","message":"No such queue"})}
    end)

    assert {:error, "QueueDoesNotExist: No such queue"} =
             SQSEventSource.receive_events(queue(@arn))

    assert {:error, error} = SQSEventSource.receive_events(queue("nonsense"))
    assert error =~ "isn't an SQS queue's ARN"
  end

  test "S53 an account's queue: read and emptied with that account's own role" do
    account = account(event_queue_name: "scheduler", regions: ["eu-west-1"])
    [queue] = EventQueues.all()

    credentials = """
    <AssumeRoleResponse><AssumeRoleResult><Credentials>
    <AccessKeyId>ROLE</AccessKeyId><SecretAccessKey>s</SecretAccessKey><SessionToken>t</SessionToken>
    <Expiration>2099-01-01T00:00:00Z</Expiration></Credentials></AssumeRoleResult></AssumeRoleResponse>
    """

    body = %{
      "detail-type" => "EC2 Instance State-change Notification",
      "account" => account.account_ref,
      "region" => "eu-west-1",
      "time" => "2026-12-27T15:00:00Z",
      "detail" => %{"instance-id" => "i-0abc"}
    }

    FakeAwsHttp.answer(fn
      %{action: "AssumeRole"} -> {200, credentials}
      %{action: "AmazonSQS.DeleteMessage"} -> {200, ""}
      _ -> {200, Jason.encode!(%{"Messages" => [message("a", body)]})}
    end)

    assert {:ok, [event]} = SQSEventSource.receive_events(queue)
    assert :ok = SQSEventSource.delete_event(queue, event)

    assert [assume, receive, delete] = FakeAwsHttp.requests()
    assert assume.input["RoleArn"] == account.role_arn
    assert %{key: "ROLE", host: "sqs.eu-west-1.amazonaws.com"} = receive

    assert receive.input["QueueUrl"] ==
             "https://sqs.eu-west-1.amazonaws.com/111111111111/scheduler"

    assert %{key: "ROLE", input: %{"ReceiptHandle" => "a"}} = delete
  end

  test "S56 checked before it is saved: looks into a queue without taking anything" do
    FakeAwsHttp.answer(fn _ -> {200, Jason.encode!(%{"Messages" => [message("a", %{})]})} end)
    assert :ok = SQSEventSource.check(queue(@arn))

    assert [%{action: "AmazonSQS.ReceiveMessage", input: input}] = FakeAwsHttp.requests()
    assert %{"VisibilityTimeout" => 0, "WaitTimeSeconds" => 0} = input

    FakeAwsHttp.answer(fn _ -> {403, ~s({"__type":"AccessDenied","message":"No"})} end)
    assert {:error, "AccessDenied: No"} = SQSEventSource.check(queue(@arn))
  end
end
