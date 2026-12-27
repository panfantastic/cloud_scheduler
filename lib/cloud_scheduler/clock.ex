defmodule CloudScheduler.Clock do
  @moduledoc """
  The only place the app reads the time, so that tests can move it.
  """

  @callback now() :: DateTime.t()

  @doc "The current time in UTC."
  def now, do: Application.fetch_env!(:cloud_scheduler, :clock).now()

  defmodule System do
    @moduledoc "The real clock."
    @behaviour CloudScheduler.Clock

    @impl true
    def now, do: DateTime.utc_now()
  end
end
