defmodule CloudScheduler.Fakes do
  @moduledoc "Starts the fakes, and empties them before each test."

  @fakes [
    CloudScheduler.FakeClock,
    CloudScheduler.FakeProvider,
    CloudScheduler.FakeEventSource,
    CloudScheduler.FakeNotifier,
    CloudScheduler.FakeAwsHttp,
    CloudScheduler.FakeSlackHttp
  ]

  def start, do: Supervisor.start_link(@fakes, strategy: :one_for_one)
  def reset, do: Enum.each(@fakes, & &1.reset())
end
