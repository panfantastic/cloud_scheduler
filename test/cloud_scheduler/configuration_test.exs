defmodule CloudScheduler.ConfigurationTest do
  use CloudScheduler.DataCase

  alias CloudScheduler.{Configuration, Settings, Tick}

  # Puts them back afterwards, as they were before anyone changed them.
  setup do
    for name <- Configuration.names(),
        do: put_setting(name, Application.fetch_env!(:cloud_scheduler, name))

    put_setting(:account_admin_emails, ["sam@example.com", "kim@example.com"])
    {:ok, user: user()}
  end

  test "S51 settings: they count at once, and after a restart", %{user: user} do
    account()
    Tick.start()

    assert :ok =
             Configuration.change(
               %{quiet_poll_minutes: "2", default_timezone: "Asia/Tokyo"},
               user
             )

    assert Settings.quiet_poll_minutes() == 2
    assert Settings.default_timezone() == "Asia/Tokyo"

    polls = fn -> length(FakeProvider.calls(:list_instances)) end
    before = polls.()
    FakeClock.advance(minute: 2)
    Tick.run()
    assert polls.() == before + 1

    # As when the app starts, with what the environment says.
    Application.put_env(:cloud_scheduler, :quiet_poll_minutes, 7)
    Application.put_env(:cloud_scheduler, :warn_minutes, 20)
    :ok = Configuration.load()
    assert Settings.quiet_poll_minutes() == 2
    assert Settings.warn_minutes() == 20
  end

  test "S51 settings: the app loads them when it starts, before anything uses them" do
    started =
      CloudScheduler.Supervisor
      |> Supervisor.which_children()
      |> Enum.reverse()
      |> Enum.map(&elem(&1, 0))

    place = fn child -> Enum.find_index(started, &(&1 == child)) end
    assert place.(Ecto.Migrator) < place.(Configuration)
    assert place.(Configuration) < place.(CloudScheduler.Inventory.Checks)
    assert place.(Configuration) < place.(CloudSchedulerWeb.Endpoint)
  end

  test "S51 settings: who changed what, and only what changed", %{user: user} do
    at("15:00")
    :ok = Configuration.change(%{warn_minutes: "20", full_poll_minutes: "60"}, user)
    at("15:05")
    :ok = Configuration.change(%{warn_minutes: "30"}, user("kim@example.com"))
    :ok = Configuration.change(%{warn_minutes: "30"}, user)

    assert [
             %{old_value: "20", value: "30", changed_by: %{email: "kim@example.com"}},
             %{name: :warn_minutes, old_value: "15", value: "20", changed_at: changed_at}
           ] = Configuration.history()

    assert changed_at == utc("15:00")
  end

  test "S51 settings: a mistake is explained, and nothing is saved", %{user: user} do
    for {changes, wrong} <- [
          {%{warn_minutes: "0"}, :warn_minutes},
          {%{warn_minutes: "ten"}, :warn_minutes},
          {%{warn_minutes: ""}, :warn_minutes},
          {%{warn_minutes: "7.5"}, :warn_minutes},
          {%{default_run_minutes: "9999999"}, :default_run_minutes},
          {%{event_log_days: "0"}, :event_log_days},
          {%{event_log_days: "367"}, :event_log_days},
          {%{default_timezone: "Mars/Olympus"}, :default_timezone},
          # Two that don't go together
          {%{quiet_poll_minutes: "8"}, :quiet_poll_minutes},
          {%{warn_minutes: "13"}, :quiet_poll_minutes},
          {%{full_poll_minutes: "6"}, :full_poll_minutes},
          {%{action_first_wait_minutes: "15"}, :action_give_up_minutes}
        ] do
      changes = Map.put(changes, :default_run_minutes, changes[:default_run_minutes] || "60")
      assert {:error, errors} = Configuration.change(changes, user)
      assert Map.keys(errors) == [wrong]
      assert is_binary(errors[wrong])
    end

    assert Configuration.history() == []
    assert Settings.default_run_minutes() == 180
  end

  test "S52 settings are restricted: nobody else can change one", %{user: user} do
    put_setting(:account_admin_emails, ["boss@example.com"])
    assert {:error, :forbidden} = Configuration.change(%{warn_minutes: "20"}, user)
    assert {:error, :forbidden} = Configuration.change(%{warn_minutes: "20"}, nil)
    assert Settings.warn_minutes() == 15
    assert Configuration.history() == []
  end

  test "S52 settings are restricted: the others aren't changed here", %{user: user} do
    assert_raise ArgumentError, fn -> Configuration.change(%{power_actions: "live"}, user) end
  end
end
