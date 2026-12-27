defmodule CloudScheduler.DataCase do
  @moduledoc """
  For tests that use the database or the fakes. Each test starts with empty ones.
  Never `async`: SQLite has one writer, and the fakes are shared.
  """

  use ExUnit.CaseTemplate

  alias Ecto.Adapters.SQL.Sandbox

  using do
    quote do
      import CloudScheduler.Factory

      alias CloudScheduler.{FakeClock, FakeEventSource, FakeNotifier, FakeProvider}
    end
  end

  setup do
    set_up()
  end

  def set_up do
    CloudScheduler.Fakes.reset()
    owner = Sandbox.start_owner!(CloudScheduler.Repo, shared: true)
    on_exit(fn -> Sandbox.stop_owner(owner) end)
  end
end
