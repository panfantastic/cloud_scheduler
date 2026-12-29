defmodule CloudScheduler.AWS.EC2ProviderTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.AWS.EC2Provider
  alias CloudScheduler.{FakeAwsHttp, Provider.InstanceInfo}

  setup do
    CloudScheduler.AWS.Session.reset()
    {:ok, account: account(sts_external_id: "ext-1")}
  end

  defp role(key, minutes \\ 60) do
    expires = FakeClock.now() |> DateTime.add(minutes, :minute) |> DateTime.to_iso8601()

    {200,
     """
     <AssumeRoleResponse xmlns="https://sts.amazonaws.com/doc/2011-06-15/"><AssumeRoleResult>
     <Credentials><AccessKeyId>#{key}</AccessKeyId><SecretAccessKey>s</SecretAccessKey>
     <SessionToken>t</SessionToken><Expiration>#{expires}</Expiration></Credentials>
     </AssumeRoleResult></AssumeRoleResponse>
     """}
  end

  defp instance(id, state, extra) do
    """
    <item><instanceId>#{id}</instanceId>
    <instanceState><code>16</code><name>#{state}</name></instanceState>
    <instanceType>t3.micro</instanceType><rootDeviceType>ebs</rootDeviceType>#{extra}</item>
    """
  end

  defp reservations(instances, more \\ "") do
    items = Enum.map(instances, &"<item><instancesSet>#{&1}</instancesSet></item>")

    {200,
     """
     <?xml version="1.0" encoding="UTF-8"?>
     <DescribeInstancesResponse xmlns="http://ec2.amazonaws.com/doc/2016-11-15/">
     <reservationSet>#{items}</reservationSet>#{more}</DescribeInstancesResponse>
     """}
  end

  test "reads every page of a region with the account's role", %{account: account} do
    tags =
      "<tagSet><item><key>Name</key><value>Café &amp; co</value></item>" <>
        "<item><key>empty</key><value/></item></tagSet>"

    FakeAwsHttp.answer(fn
      %{action: "AssumeRole"} ->
        role("ROLE")

      %{input: %{"NextToken" => "more"}} ->
        reservations([
          instance("i-3", "shutting-down", "<instanceLifecycle>spot</instanceLifecycle>")
        ])

      _ ->
        reservations(
          [instance("i-1", "running", tags) <> instance("i-2", "stopped", "<tagSet/>")],
          "<nextToken>more</nextToken>"
        )
    end)

    assert {:ok, infos} = EC2Provider.list_instances(account, "eu-west-1")

    assert [
             %InstanceInfo{
               external_id: "i-1",
               region: "eu-west-1",
               state: :running,
               instance_type: "t3.micro",
               tags: %{"Name" => "Café & co", "empty" => ""},
               spot?: false
             },
             %InstanceInfo{external_id: "i-2", state: :stopped, tags: none},
             %InstanceInfo{external_id: "i-3", state: :shutting_down, spot?: true}
           ] = Enum.sort_by(infos, & &1.external_id)

    assert none == %{}

    assert [assume, first, second] = FakeAwsHttp.requests()
    assert %{key: "OWN", host: "sts.eu-west-1.amazonaws.com"} = assume

    assert %{"RoleArn" => "arn:aws:iam::111111111111:role/scheduler", "ExternalId" => "ext-1"} =
             assume.input

    assert %{key: "ROLE", host: "ec2.eu-west-1.amazonaws.com"} = first
    assert %{key: "ROLE"} = second
  end

  test "keeps a role's credentials until shortly before they expire", %{account: account} do
    FakeAwsHttp.answer(fn
      %{action: "AssumeRole"} -> role("ROLE")
      _ -> reservations([])
    end)

    assumed = fn -> Enum.count(FakeAwsHttp.requests(), &(&1.action == "AssumeRole")) end

    {:ok, []} = EC2Provider.list_instances(account, "eu-west-1")
    FakeClock.advance(minute: 54)
    {:ok, []} = EC2Provider.list_instances(account, "eu-west-2")
    assert assumed.() == 1

    FakeClock.advance(minute: 2)
    {:ok, []} = EC2Provider.list_instances(account, "eu-west-1")
    assert assumed.() == 2
  end

  test "S48 check now: new credentials, for that role only", %{account: account} do
    other = account(name: "Other", account_ref: "222222222222")

    FakeAwsHttp.answer(fn
      %{action: "AssumeRole"} -> role("ROLE")
      _ -> reservations([])
    end)

    read = fn ->
      for a <- [account, other], do: {:ok, []} = EC2Provider.list_instances(a, "eu-west-1")
    end

    read.()
    EC2Provider.renew_credentials(account)
    read.()

    assert for(
             %{action: "AssumeRole"} = request <- FakeAwsHttp.requests(),
             do: request.input["RoleArn"]
           ) ==
             [account.role_arn, other.role_arn, account.role_arn]
  end

  test "says what went wrong", %{account: account} do
    one = %{external_id: "i-1", region: "eu-west-1", account: account}

    FakeAwsHttp.answer(fn _ ->
      {403,
       "<ErrorResponse><Error><Type>Sender</Type><Code>AccessDenied</Code>" <>
         "<Message>User isn&apos;t authorized</Message></Error></ErrorResponse>"}
    end)

    assert {:error, error} = EC2Provider.list_instances(account, "eu-west-1")

    assert error ==
             "Can't assume arn:aws:iam::111111111111:role/scheduler: " <>
               "AccessDenied: User isn't authorized"

    failure = fn code ->
      {400,
       "<Response><Errors><Error><Code>#{code}</Code><Message>No</Message></Error></Errors></Response>"}
    end

    FakeAwsHttp.answer(fn
      %{action: "AssumeRole"} -> role("ROLE")
      %{action: "DescribeInstances"} -> failure.("InvalidInstanceID.NotFound")
      _ -> failure.("UnauthorizedOperation")
    end)

    assert {:error, :not_found} = EC2Provider.get_instance(one)
    assert {:error, "UnauthorizedOperation: No"} = EC2Provider.stop(one)

    FakeAwsHttp.answer(fn _ -> {503, "<html>busy</html>"} end)
    assert {:error, "AWS answered with HTTP status 503"} = EC2Provider.start(one)
  end

  test "starts and stops one instance", %{account: account} do
    one = %{external_id: "i-1", region: "eu-west-1", account: account}

    FakeAwsHttp.answer(fn
      %{action: "AssumeRole"} -> role("ROLE")
      %{action: action} -> {200, "<#{action}Response><instancesSet/></#{action}Response>"}
    end)

    assert :ok = EC2Provider.start(one)
    assert :ok = EC2Provider.stop(one)

    assert [_, start, stop] = FakeAwsHttp.requests()
    assert %{action: "StartInstances", key: "ROLE", input: %{"InstanceId.1" => "i-1"}} = start
    assert %{action: "StopInstances", key: "ROLE", input: %{"InstanceId.1" => "i-1"}} = stop
  end

  test "credentials that take too long to come are an error a person can act on" do
    put_setting(:aws_credentials, fn -> exit({:timeout, {:gen_server, :call, []}}) end)

    assert CloudScheduler.AWS.Session.for_app("eu-west-1") ==
             {:error, "The app has no AWS credentials of its own"}
  end
end
