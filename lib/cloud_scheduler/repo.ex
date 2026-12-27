defmodule CloudScheduler.Repo do
  use AshSqlite.Repo, otp_app: :cloud_scheduler

  @impl true
  def write_transactions?, do: true

  # The version bundled with exqlite, not the system's.
  @impl true
  def min_sqlite_version, do: %Version{major: 3, minor: 53, patch: 4}
end
