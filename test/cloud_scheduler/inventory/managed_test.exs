defmodule CloudScheduler.Inventory.ManagedTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.Inventory.Poller
  alias CloudScheduler.{Scheduling, Tick}

  test "S4 not managed: no start or stop is ever sent, whatever happens" do
    account()
    cloud_instance("i-none", state: :running, tags: %{"InstanceScheduler" => nil})
    cloud_instance("i-false", state: :running, tags: %{"InstanceScheduler" => "false"})
    Tick.start()

    for _ <- 1..30 do
      FakeClock.advance(minute: 10)
      Tick.run()
    end

    for id <- ["i-none", "i-false"] do
      instance = seen(id)
      refute instance.managed
      assert {:error, error} = Scheduling.stop_run(instance.id)
      assert Exception.message(error) =~ "InstanceScheduler tag is missing or turned off"
      assert {:error, _} = Scheduling.start_run(instance.id)
    end

    assert length(FakeProvider.calls(:list_instances)) > 30
    assert FakeProvider.calls(:start) == []
    assert FakeProvider.calls(:stop) == []

    assert listed() == []
    assert listed(%{show_unmanaged: true}) == ["i-false", "i-none"]
  end

  test "S22 tag values: only the configured key and values mean managed" do
    account()

    for value <- ["true", "Yes", "false", ""] do
      cloud_instance("i-#{value}", tags: %{"InstanceScheduler" => value, "Schedule" => "ON"})
    end

    cloud_instance("i-other", tags: %{"InstanceScheduler" => "true", "Schedule" => "true"})
    cloud_instance("i-case", tags: %{"InstanceScheduler" => nil, "instancescheduler" => "true"})

    Poller.poll_all()
    assert Enum.sort(listed()) == ["i-Yes", "i-other", "i-true"]

    put_setting(:managed_tag_key, "Schedule")
    put_setting(:managed_tag_values, ["on"])
    Poller.poll_all()
    assert Enum.sort(listed()) == ["i-", "i-Yes", "i-false", "i-true"]
  end

  test "S22 tag values: the usual words for yes, and nothing else, by default" do
    account()
    yes = ["true", "True", "t", "yes", "YES", "y", "on", "On", "1"]
    no = ["false", "f", "no", "n", "off", "0", "", "2", "11", "none", "yes please", "maybe"]

    for value <- yes ++ no,
        do: cloud_instance("i-#{value}", tags: %{"InstanceScheduler" => value})

    Poller.poll_all()
    assert Enum.sort(listed()) == yes |> Enum.map(&"i-#{&1}") |> Enum.sort()
  end

  test "S22 tag values: a running instance gets a stop once its value counts as yes" do
    account()
    cloud_instance("i-1", state: :running, tags: %{"InstanceScheduler" => "1"})
    put_setting(:managed_tag_values, ["true"])
    at("10:00")
    Tick.start()
    assert runs("i-1") == []

    put_setting(:managed_tag_values, ["true", "1"])
    at("15:00")
    Tick.start()
    assert open_run("i-1").stop_at == utc("18:00")
  end

  test "S31 can't be controlled: spot, instance store and Auto Scaling instances are refused" do
    account()
    cloud_instance("i-spot", spot?: true)
    cloud_instance("i-store", root_device_type: :instance_store)
    cloud_instance("i-group", tags: %{"aws:autoscaling:groupName" => "web"})
    cloud_instance("i-plain")
    Poller.poll_all()

    for id <- ["i-spot", "i-store", "i-group"] do
      assert %{managed: true, controllable: false} = instance = seen(id)
      assert {:error, error} = Scheduling.stop_run(instance.id)
      assert Exception.message(error) =~ "can't start or stop this instance"
    end

    assert %{managed: true, controllable: true} = seen("i-plain")
    assert FakeProvider.calls(:stop) == []
  end
end
