defmodule CloudSchedulerWeb.InstancesApiTest do
  use CloudSchedulerWeb.ConnCase

  alias CloudScheduler.FakeProvider
  alias CloudScheduler.Inventory.Poller

  setup %{conn: conn} do
    account()
    {:ok, conn: conn |> signed_in() |> put_req_header("accept", "application/vnd.api+json")}
  end

  defp ids(conn, path) do
    for %{"attributes" => a} <- (conn |> get(path) |> json_response(200))["data"],
        do: a["external_id"]
  end

  defp post_json(conn, path) do
    conn |> put_req_header("content-type", "application/vnd.api+json") |> post(path, "{}")
  end

  test "lists and reads instances, with a filter on any tag", %{conn: conn} do
    cloud_instance("i-1",
      state: :running,
      instance_type: "t3.micro",
      tags: %{"environment" => "prod", "team" => "ops"}
    )

    cloud_instance("i-2", tags: %{"environment" => "dev"})
    Poller.poll_all()

    assert ids(conn, "/api/instances") == ["i-1", "i-2"]
    assert ids(conn, "/api/instances?tags[team]=ops") == ["i-1"]
    assert ids(conn, "/api/instances?tags[environment]=dev") == ["i-2"]

    body = conn |> get("/api/instances/#{seen("i-1").id}") |> json_response(200)

    assert %{
             "observed_state" => "running",
             "managed" => true,
             "instance_type" => "t3.micro",
             "tags" => %{"team" => "ops"}
           } =
             body["data"]["attributes"]
  end

  test "S72 AWS details: the API gives them and filters by them", %{conn: conn} do
    account(account_ref: "222222222222", regions: ["eu-west-1", "us-east-1"])
    put = &cloud_instance(&1, [account_ref: "222222222222"] ++ &2)
    put.("i-1", instance_type: "t3.micro", tags: %{"region" => "us-east-1"})
    put.("i-2", instance_type: "m5.large", region: "us-east-1")
    Poller.poll_all()

    assert ids(conn, "/api/instances?filter[instance_type]=t3.micro") == ["i-1"]
    assert ids(conn, "/api/instances?filter[region]=us-east-1") == ["i-2"]
    # A tag of that name is still a tag.
    assert ids(conn, "/api/instances?tags[region]=us-east-1") == ["i-1"]
  end

  test "S4 not managed: the API refuses and hides them by default", %{conn: conn} do
    cloud_instance("i-none", state: :running, tags: %{"InstanceScheduler" => nil})
    cloud_instance("i-false", state: :running, tags: %{"InstanceScheduler" => "false"})
    Poller.poll_all()

    for id <- ["i-none", "i-false"], action <- ["stop", "start"] do
      conn = post_json(conn, "/api/instances/#{seen(id).id}/#{action}")
      assert conn.status in 400..499
      assert [%{"detail" => detail}] = json_response(conn, conn.status)["errors"]
      assert detail =~ "isn't managed by the scheduler"
      assert detail =~ "tag to true"
    end

    assert FakeProvider.calls(:stop) == [] and FakeProvider.calls(:start) == []
    assert ids(conn, "/api/instances") == []
    assert ids(conn, "/api/instances?show_unmanaged=true") == ["i-false", "i-none"]
  end

  test "S31 can't be controlled: the API refuses to stop it", %{conn: conn} do
    cloud_instance("i-spot", state: :running, spot?: true)
    Poller.poll_all()

    conn = post_json(conn, "/api/instances/#{seen("i-spot").id}/stop")
    assert conn.status in 400..499
    assert [%{"detail" => detail}] = json_response(conn, conn.status)["errors"]
    assert detail =~ "can't start or stop this instance"
    assert FakeProvider.calls(:stop) == []
  end
end
