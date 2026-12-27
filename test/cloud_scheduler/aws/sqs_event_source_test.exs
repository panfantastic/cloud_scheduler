defmodule CloudScheduler.AWS.SQSEventSourceTest do
  use CloudScheduler.DataCase

  import ExUnit.CaptureLog

  alias CloudScheduler.AWS.SQSEventSource
  alias CloudScheduler.FakeAwsHttp

  @queue "https://sqs.eu-west-2.amazonaws.com/333333333333/scheduler"

  defp message(receipt, body), do: %{"ReceiptHandle" => receipt, "Body" => Jason.encode!(body)}

  test "reads state and tag changes with the app's own role, and deletes them" do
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

    log =
      capture_log(fn ->
        assert {:ok, [first, second]} = SQSEventSource.receive_events(@queue)

        assert %{
                 kind: :state_change,
                 instance_id: "i-0abc",
                 account_ref: "111111111111",
                 region: "us-east-1",
                 at: ~U[2026-12-27 15:00:00Z]
               } = first

        assert %{kind: :tag_change, instance_id: "i-0def"} = second
        assert :ok = SQSEventSource.delete_event(@queue, first)
      end)

    assert log =~ "isn't about an instance"

    assert [receive, drop, delete] = FakeAwsHttp.requests()
    assert %{key: "OWN", host: "sqs.eu-west-2.amazonaws.com"} = receive
    assert %{"QueueUrl" => @queue, "WaitTimeSeconds" => 20} = receive.input
    assert drop.input["ReceiptHandle"] == "c"
    assert delete.input == %{"QueueUrl" => @queue, "ReceiptHandle" => "a"}
  end

  test "an empty queue and a refusal" do
    FakeAwsHttp.answer(fn _ -> {200, "{}"} end)
    assert {:ok, []} = SQSEventSource.receive_events(@queue)

    FakeAwsHttp.answer(fn _ ->
      {400, ~s({"__type":"com.amazonaws.sqs#QueueDoesNotExist","message":"No such queue"})}
    end)

    assert {:error, "QueueDoesNotExist: No such queue"} = SQSEventSource.receive_events(@queue)
    assert {:error, error} = SQSEventSource.receive_events("nonsense")
    assert error =~ "isn't an SQS queue URL"
  end
end
