defmodule CloudScheduler.ReleaseTest do
  # Has a database of its own, because a copy can't be made inside a test's transaction.
  use ExUnit.Case

  alias CloudScheduler.Release
  alias Exqlite.Sqlite3

  setup do
    dir = Path.join(System.tmp_dir!(), "release_test_#{System.unique_integer([:positive])}")
    File.mkdir_p!(dir)
    on_exit(fn -> File.rm_rf!(dir) end)
    {:ok, dir: dir}
  end

  defp rows(path) do
    {:ok, db} = Sqlite3.open(path, mode: :readonly)
    {:ok, statement} = Sqlite3.prepare(db, "SELECT name FROM things ORDER BY name")
    {:ok, rows} = Sqlite3.fetch_all(db, statement)
    :ok = Sqlite3.release(db, statement)
    :ok = Sqlite3.close(db)
    List.flatten(rows)
  end

  test "S85 a backup: has what was only in the write-ahead log, in one file", %{dir: dir} do
    from = Path.join(dir, "app.db")
    # The app, which has it open.
    {:ok, db} = Sqlite3.open(from)
    :ok = Sqlite3.execute(db, "PRAGMA journal_mode=WAL")
    :ok = Sqlite3.execute(db, "PRAGMA wal_autocheckpoint=0")
    :ok = Sqlite3.execute(db, "CREATE TABLE things (name TEXT)")
    :ok = Sqlite3.execute(db, "INSERT INTO things VALUES ('kept')")
    assert File.stat!(from <> "-wal").size > 0

    to = Path.join(dir, "it's a copy.db")
    assert :ok = Release.backup(from, to)
    :ok = Sqlite3.execute(db, "INSERT INTO things VALUES ('later')")
    assert rows(to) == ["kept"]
    assert Path.wildcard(to <> "-*") == []

    # It never writes over another file.
    assert {:error, _why} = Release.backup(from, to)
    assert rows(to) == ["kept"]
    :ok = Sqlite3.close(db)
  end

  test "S85 a backup: of a database that isn't there", %{dir: dir} do
    from = Path.join(dir, "app.db")
    assert {:error, _why} = Release.backup(from, Path.join(dir, "copy.db"))
    refute File.exists?(from)
  end

  @good %{
    "PUBLIC_URL" => "https://scheduler.example.com",
    "SECRET_KEY_BASE" => String.duplicate("s", 64),
    "PHX_SERVER" => "true"
  }

  test "S86 the settings: what would only show later is said at once" do
    assert Release.problem(@good) == nil
    assert Release.problem(%{@good | "PUBLIC_URL" => ""}) =~ "PUBLIC_URL must be"
    assert Release.problem(%{@good | "PUBLIC_URL" => "scheduler.example.com"}) =~ "PUBLIC_URL"
    assert Release.problem(%{@good | "SECRET_KEY_BASE" => "short"}) =~ "SECRET_KEY_BASE"
    assert Release.problem(Map.delete(@good, "PHX_SERVER")) =~ "PHX_SERVER"
  end

  test "S86 the settings: an address that the app can't use" do
    assert Release.address_problem({127, 0, 0, 1}, 4000) == nil
    assert Release.address_problem({0, 0, 0, 0}, 4000) == nil
    assert Release.address_problem({127, 0, 0, 1}, 443) =~ "PORT must be"
    assert Release.address_problem({192, 0, 2, 1}, 4000) =~ "LISTEN_IP must be"
  end

  test "S86 the settings: an address for the metrics that the app can't use" do
    here = {127, 0, 0, 1}
    assert Release.metrics_problem(nil, 4000) == nil
    assert Release.metrics_problem([ip: here, port: 4001], 4000) == nil
    assert Release.metrics_problem([ip: here, port: 4000], 4000) =~ "METRICS_PORT must be another"
    assert Release.metrics_problem([ip: here, port: 80], 4000) =~ "METRICS_PORT must be from"

    assert Release.metrics_problem([ip: {192, 0, 2, 1}, port: 4001], 4000) =~
             "METRICS_LISTEN_IP must be"
  end

  test "S89 metrics: the settings for them" do
    read = fn env ->
      for {name, value} <- env, do: System.put_env(name, value)
      config = Config.Reader.read!("config/runtime.exs", env: :dev)
      for {name, _value} <- env, do: System.delete_env(name)
      config[:cloud_scheduler][:metrics]
    end

    on_exit(fn ->
      for name <- ["METRICS_PORT", "METRICS_LISTEN_IP"], do: System.delete_env(name)
    end)

    assert read.([]) == nil
    assert read.(%{"METRICS_PORT" => " "}) == nil
    assert read.(%{"METRICS_PORT" => "4001"}) == [ip: {127, 0, 0, 1}, port: 4001]

    assert read.(%{"METRICS_PORT" => "4001", "METRICS_LISTEN_IP" => "::1"}) ==
             [ip: {0, 0, 0, 0, 0, 0, 0, 1}, port: 4001]

    assert_raise RuntimeError, ~r/METRICS_LISTEN_IP must be/, fn ->
      read.(%{"METRICS_PORT" => "4001", "METRICS_LISTEN_IP" => "localhost"})
    end
  end

  test "S86 the settings: a number that isn't one" do
    for name <- ["PORT", "WARN_MINUTES"], value <- ["four", "15m", ""] do
      System.put_env(name, value)
      on_exit(fn -> System.delete_env(name) end)

      assert_raise RuntimeError, ~r/#{name} must be a whole number/, fn ->
        Config.Reader.read!("config/runtime.exs", env: :dev)
      end

      System.delete_env(name)
    end
  end
end
