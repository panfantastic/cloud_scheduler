defmodule CloudScheduler.TickTest do
  use CloudScheduler.DataCase

  import ExUnit.CaptureLog

  alias CloudScheduler.{FakeProvider, Inventory, Scheduling, Tick, Ticker}
  alias CloudScheduler.Inventory.AccountSwitch

  test "runs its steps in order, and a failing step doesn't hold up the next" do
    test = self()

    steps = [
      poll: fn -> send(test, :poll) end,
      warn: fn -> raise "Slack is down" end,
      fire: fn -> exit(:gone) end,
      stop: fn -> send(test, :stop) end
    ]

    log = capture_log(fn -> assert :ok = Tick.run(steps) end)

    assert {:messages, [:poll, :stop]} = Process.info(self(), :messages)
    assert log =~ "Tick step warn failed" and log =~ "Slack is down"
    assert log =~ "Tick step fire failed"
  end

  test "can be run by calling it" do
    assert :ok = Tick.run()
  end

  test "a tick's own length doesn't delay the next one" do
    assert Ticker.wait(60_000, 0) == 60_000
    assert Ticker.wait(60_000, 20_000) == 40_000
    assert Ticker.wait(60_000, 75_000) == 0
  end

  test "the ticker never runs two ticks at once" do
    test = self()

    tick = fn ->
      send(test, {:started, self()})

      receive do
        :finish -> :ok
      end
    end

    start_supervised!({Ticker, interval: 1, start: fn -> :ok end, tick: tick})

    assert_receive {:started, ticker}
    refute_receive {:started, _}, 30
    send(ticker, :finish)
    assert_receive {:started, ^ticker}
    send(ticker, :finish)
  end

  describe "S60 on time: the next look comes sooner than a minute" do
    setup do
      account()
      cloud_instance("i-1")
      at("15:00")
      Tick.start()
      Tick.run()
    end

    test "for a stop, a start, and what AWS is still busy with" do
      assert Tick.next_look(utc("15:00"), utc("15:00")) == nil

      schedule("i-1", cron: "0 17 * * *", timezone: "Etc/UTC")
      assert Tick.next_look(utc("15:00"), utc("15:00")) == utc("17:00")

      # Accepted, and AWS still says that it is off.
      FakeProvider.lag(:start, 5)
      run = Scheduling.start_run!(seen("i-1").id, %{minutes: 60}, actor: user())
      assert Tick.next_look(utc("15:00"), utc("15:00")) == DateTime.add(utc("15:00"), 10)

      at("15:05")
      Tick.run()
      assert Tick.next_look(utc("15:05"), utc("15:05")) == run.stop_at

      # Passed since the last look, as when that took long.
      assert Tick.next_look(utc("15:59"), utc("16:30")) == utc("16:00")
      assert Tick.next_look(utc("16:59"), utc("17:01")) == utc("17:00")
      # Passed before it, so it couldn't be begun then.
      assert Tick.next_look(utc("16:30"), utc("16:30")) == DateTime.add(utc("16:30"), 10)

      # The app waits for it in real time.
      at("15:59")
      assert Ticker.until_next_look(utc("15:59")) == 60_001
      at("16:01")
      assert Ticker.until_next_look(utc("15:59")) == 1

      # At its stop time it is this look that stops it, without the polls and warnings.
      at("16:00")
      Tick.look()
      assert sent(:stop) == ["16:00"]
      assert open_run("i-1") == nil

      at("17:00")
      FakeProvider.lag(:start, 0)
      Tick.look()
      assert List.last(sent(:start)) == "17:00"
      assert %{origin: :cron, status: :running} = open_run("i-1")
    end

    test "and what has settled in between is seen by the next look" do
      FakeProvider.lag(:start, 1)
      Scheduling.start_run!(seen("i-1").id, %{}, actor: user())
      assert %{status: :starting} = open_run("i-1")
      at("15:01")
      Tick.look()
      assert %{status: :running} = open_run("i-1")
      assert seen("i-1").observed_state == :running
    end

    test "but not for an account that is switched off, or a stop that has failed" do
      schedule("i-1", cron: "0 17 * * *", timezone: "Etc/UTC")
      run = Scheduling.start_run!(seen("i-1").id, %{minutes: 60}, actor: user())
      Scheduling.update_run!(run, %{status: :stop_failed})
      AccountSwitch.off(seen("i-1") |> Ash.load!(:account) |> Map.fetch!(:account))
      assert Tick.next_look(utc("15:00"), utc("15:00")) == nil
    end
  end

  test "S60 on time: the ticker looks when it is due, and again when something changes" do
    test = self()
    {:ok, next} = Agent.start_link(fn -> 1 end)

    start_supervised!(
      {Ticker,
       interval: 60_000,
       settle: 1,
       tick: fn -> send(test, :tick) end,
       next: fn %DateTime{} -> Agent.get_and_update(next, &{&1, nil}) end}
    )

    assert_receive :tick
    assert_receive :tick
    refute_receive _any, 30

    Agent.update(next, fn _ -> 1 end)
    Inventory.broadcast_change()
    assert_receive :tick
    refute_receive :tick, 30
  end
end
