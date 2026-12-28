defmodule CloudSchedulerWeb.Zones do
  @moduledoc "The time zones that people can choose from."

  # Every name that is in use: those with rules of their own, and those that share
  # them, such as Europe/Oslo. Names that have been replaced are left out.
  @zone_dir :tz |> :code.priv_dir() |> Path.join("tzdata*") |> Path.wildcard() |> hd()
  @external_resource Path.join(@zone_dir, "zone1970.tab")
  @external_resource Path.join(@zone_dir, "backward")

  @own_rules @zone_dir
             |> Path.join("zone1970.tab")
             |> File.read!()
             |> String.split("\n", trim: true)
             |> Enum.reject(&String.starts_with?(&1, "#"))
             |> Enum.map(&(&1 |> String.split("\t") |> Enum.at(2)))

  @shared_rules @zone_dir
                |> Path.join("backward")
                |> File.read!()
                |> String.split("# Pre-2013 practice")
                |> Enum.at(1)
                |> String.split("# Non-zone.tab locations")
                |> hd()
                |> then(&Regex.scan(~r/^Link\s+\S+\s+(\S+)/m, &1, capture: :all_but_first))
                |> List.flatten()

  @zones (@own_rules ++ @shared_rules) |> Enum.uniq() |> Enum.sort()

  def all, do: @zones
end
