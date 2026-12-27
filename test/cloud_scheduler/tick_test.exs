defmodule CloudScheduler.TickTest do
  use CloudScheduler.DataCase

  import ExUnit.CaptureLog

  alias CloudScheduler.{Tick, Ticker}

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
end
