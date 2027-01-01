defmodule CloudScheduler.Inventory.CloudAccountTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.Inventory
  alias CloudScheduler.Inventory.Poller

  test "refuses what could never work" do
    account()
    role = "arn:aws:iam::333333333333:role/x"

    for {attrs, message} <- [
          {%{account_ref: "123"}, "must match"},
          {%{role_arn: "scheduler"}, "must match"},
          {%{role_arn: "arn:aws:iam::444444444444:role/x"}, "different account"},
          {%{regions: []}, "1 or more"},
          {%{regions: ["Ireland"]}, "must match"},
          {%{account_ref: "111111111111", role_arn: "arn:aws:iam::111111111111:role/x"},
           "already here"}
        ] do
      valid = %{name: "X", account_ref: "333333333333", role_arn: role, regions: ["us-east-1"]}
      assert {:error, error} = Inventory.create_account(Map.merge(valid, attrs))
      assert {attrs, Exception.message(error) =~ message} == {attrs, true}
    end
  end

  test "refuses admin fields that are absurdly long" do
    account()

    valid = %{
      account_ref: "333333333333",
      role_arn: "arn:aws:iam::333333333333:role/x",
      regions: ["us-east-1"]
    }

    long = String.duplicate("x", 5_000)

    for field <- [:name, :slack_tag_key, :specific_slack_channel] do
      attrs = valid |> Map.put(:name, "X") |> Map.put(field, long)
      assert {:error, error} = Inventory.create_account(attrs)
      assert {field, Exception.message(error) =~ "less than or equal to"} == {field, true}
    end
  end

  test "a region taken off the account leaves the list" do
    account = account(regions: ["eu-west-1", "eu-west-2"])
    cloud_instance("i-1")
    cloud_instance("i-2", region: "eu-west-2")
    Poller.poll_all()
    assert listed() == ["i-1", "i-2"]

    Inventory.update_account!(account, %{regions: ["eu-west-1"]})
    assert listed() == ["i-1"]
  end
end
