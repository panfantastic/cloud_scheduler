defmodule CloudScheduler.Release do
  @moduledoc """
  What the installer runs with the release's `eval`, which starts nothing.
  See `install/package/scheduler.sh`.
  """

  alias CloudScheduler.Settings
  alias Exqlite.Sqlite3

  @app :cloud_scheduler

  @doc "Ends with an error, and says what is wrong, if the app couldn't run with these settings."
  def check! do
    Application.load(@app)
    if problem = problem(System.get_env()) || address_problem(), do: fail(problem)

    try do
      Settings.validate!()
    rescue
      error -> fail(Exception.message(error))
    end

    :ok
  end

  @doc "What is wrong with the settings that the app itself only finds out about later, or nil."
  def problem(env) do
    url = URI.parse(env["PUBLIC_URL"] || "")

    cond do
      url.scheme not in ["http", "https"] or url.host in [nil, ""] ->
        "PUBLIC_URL must be the address that people open, such as " <>
          "https://scheduler.example.com. Got: #{inspect(env["PUBLIC_URL"])}"

      byte_size(env["SECRET_KEY_BASE"] || "") < 64 ->
        "SECRET_KEY_BASE must be at least 64 characters. Make one with: openssl rand -base64 48"

      env["PHX_SERVER"] in [nil, ""] ->
        "PHX_SERVER must be true, or the app answers no requests."

      true ->
        nil
    end
  end

  defp address_problem do
    http = @app |> Application.fetch_env!(CloudSchedulerWeb.Endpoint) |> Keyword.fetch!(:http)

    address_problem(http[:ip], http[:port]) ||
      metrics_problem(Application.fetch_env!(@app, :metrics), http[:port])
  end

  @doc false
  def metrics_problem(nil, _app_port), do: nil

  def metrics_problem(address, app_port) do
    if address[:port] == app_port,
      do: "METRICS_PORT must be another one than PORT. Got: #{app_port} for both",
      else: address_problem(address[:ip], address[:port], "METRICS_")
  end

  @doc false
  def address_problem(ip, port, prefix \\ "") do
    # Any port, because the app itself can have its own at the moment.
    case :gen_tcp.listen(0, ip: ip) do
      _ when port not in 1024..65_535 ->
        "#{prefix}PORT must be from 1024 to 65535, because the app has no special rights. Got: #{port}"

      {:ok, socket} ->
        :gen_tcp.close(socket)

        nil

      {:error, _reason} ->
        "#{prefix}LISTEN_IP must be an address of this machine, or 0.0.0.0 for all of them. " <>
          "Got: #{:inet.ntoa(ip)}"
    end
  end

  @doc "Copies the database to a new file, also while the app is using it. Ends with an error if it can't."
  def backup!(to) do
    Application.load(@app)
    from = @app |> Application.fetch_env!(CloudScheduler.Repo) |> Keyword.fetch!(:database)

    with {:error, error} <- backup(from, to),
         do: fail("Can't copy the database: #{inspect(error)}")
  end

  @doc false
  # A plain copy of the files could miss what is still in the write-ahead log, or catch
  # them halfway through a change.
  def backup(from, to) do
    with {:ok, db} <- Sqlite3.open(from, mode: [:readonly]) do
      try do
        with :ok <- Sqlite3.execute(db, "PRAGMA busy_timeout=30000"),
             do: Sqlite3.execute(db, "VACUUM INTO '#{String.replace(to, "'", "''")}'")
      after
        Sqlite3.close(db)
      end
    end
  end

  defp fail(message) do
    IO.puts(:stderr, message)
    System.halt(1)
  end
end
