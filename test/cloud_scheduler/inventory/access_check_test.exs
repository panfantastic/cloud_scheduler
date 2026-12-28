defmodule CloudScheduler.Inventory.AccessCheckTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.Inventory.AccessCheck

  @typed %{
    name: "Main",
    account_ref: "111111111111",
    role_arn: "arn:aws:iam::111111111111:role/scheduler",
    sts_external_id: nil,
    regions: ["eu-west-1", "eu-west-2"],
    event_queue_name: nil
  }

  defp read, do: for(%{region: region} <- FakeProvider.calls(:list_instances), do: region)

  test "S56 checked before it is saved: a new account, in every region, with new credentials" do
    assert AccessCheck.run(nil, @typed) == :ok
    assert Enum.sort(read()) == ["eu-west-1", "eu-west-2"]
    assert [_] = FakeProvider.calls(:renew_credentials)

    FakeProvider.fail([region: "eu-west-2"], "UnauthorizedOperation: You may not do this.")

    assert {:error,
            ["Can't read eu-west-2: UnauthorizedOperation: You may not do this. " <> todo]} =
             AccessCheck.run(nil, @typed)

    assert todo =~ "Check the role"

    for {error, advice} <- [
          {"The app has no AWS credentials of its own", "Sign the app in to AWS"},
          {"Can't assume it: ExpiredToken: Old", "Sign the app in to AWS"},
          {"Can't reach AWS: nxdomain", "Check the region's name"}
        ] do
      FakeProvider.recover()
      FakeProvider.fail([], error)
      assert {:error, [line]} = AccessCheck.run(nil, @typed)
      assert line =~ advice
      refute line =~ "Check the role"
    end

    # The same trouble everywhere is said once.
    FakeProvider.recover()
    FakeProvider.fail([], "Can't assume it: AccessDenied")
    assert {:error, [line]} = AccessCheck.run(nil, @typed)
    assert line =~ "Can't read eu-west-1, eu-west-2: Can't assume it: AccessDenied."
  end

  test "S56 checked before it is saved: an edit, only as far as it changes what is reached" do
    account = account(regions: ["eu-west-1", "eu-west-2"])
    FakeProvider.fail([], "AccessDenied")

    for same <- [@typed, %{@typed | name: "Other"}, %{@typed | regions: ["eu-west-1"]}],
        do: assert(AccessCheck.run(account, same) == :ok)

    assert read() == []

    assert {:error, [line]} =
             AccessCheck.run(account, %{@typed | regions: ["eu-west-1", "eu-west-3"]})

    assert line =~ "Can't read eu-west-3: AccessDenied."
    assert read() == ["eu-west-3"]

    for change <- [%{role_arn: @typed.role_arn <> "2"}, %{sts_external_id: "secret"}] do
      assert {:error, [line]} = AccessCheck.run(account, Map.merge(@typed, change))
      assert line =~ "Can't read eu-west-1, eu-west-2: "
    end
  end

  test "S56 checked before it is saved: a queue that no region has" do
    account = account(regions: ["eu-west-1", "eu-west-2"])
    typed = %{@typed | event_queue_name: "scheduler"}
    assert AccessCheck.run(account, typed) == :ok
    assert read() == []

    FakeEventSource.fail("QueueDoesNotExist", "arn:aws:sqs:eu-west-1:111111111111:scheduler")
    assert AccessCheck.run(account, typed) == :ok

    FakeEventSource.fail("QueueDoesNotExist", "arn:aws:sqs:eu-west-2:111111111111:scheduler")
    assert {:error, [line]} = AccessCheck.run(account, typed)

    assert line =~
             "Can't read the event queue scheduler in eu-west-1, eu-west-2: QueueDoesNotExist."

    # One that is already there and broken doesn't stand in the way of another change.
    account = account(name: "Lab", account_ref: "222222222222", event_queue_name: "scheduler")
    FakeEventSource.fail("QueueDoesNotExist")
    same = Map.take(account, Map.keys(@typed))
    assert AccessCheck.run(account, %{same | name: "Other"}) == :ok
    assert AccessCheck.run(account, %{same | event_queue_name: nil}) == :ok
    assert AccessCheck.run(account, %{same | role_arn: same.role_arn <> "2"}) == :ok
    assert {:error, [_]} = AccessCheck.run(nil, same)
  end
end
