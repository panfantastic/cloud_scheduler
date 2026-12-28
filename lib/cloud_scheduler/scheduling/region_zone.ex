defmodule CloudScheduler.Scheduling.RegionZone do
  @moduledoc """
  The local time zone of each AWS region, which a new schedule starts out with.

  AWS lists its regions with their places, but not their time zones:
  https://docs.aws.amazon.com/global-infrastructure/latest/regions/aws-regions.html
  A region that is missing here gets the fallback time zone from the settings.
  """

  @zones %{
    "af-south-1" => "Africa/Johannesburg",
    "ap-east-1" => "Asia/Hong_Kong",
    "ap-east-2" => "Asia/Taipei",
    "ap-northeast-1" => "Asia/Tokyo",
    "ap-northeast-2" => "Asia/Seoul",
    "ap-northeast-3" => "Asia/Tokyo",
    "ap-south-1" => "Asia/Kolkata",
    "ap-south-2" => "Asia/Kolkata",
    "ap-southeast-1" => "Asia/Singapore",
    "ap-southeast-2" => "Australia/Sydney",
    "ap-southeast-3" => "Asia/Jakarta",
    "ap-southeast-4" => "Australia/Melbourne",
    "ap-southeast-5" => "Asia/Kuala_Lumpur",
    "ap-southeast-6" => "Pacific/Auckland",
    "ap-southeast-7" => "Asia/Bangkok",
    "ca-central-1" => "America/Toronto",
    "ca-west-1" => "America/Edmonton",
    "cn-north-1" => "Asia/Shanghai",
    "cn-northwest-1" => "Asia/Shanghai",
    "eu-central-1" => "Europe/Berlin",
    "eu-central-2" => "Europe/Zurich",
    "eu-north-1" => "Europe/Stockholm",
    "eu-south-1" => "Europe/Rome",
    "eu-south-2" => "Europe/Madrid",
    "eu-west-1" => "Europe/Dublin",
    "eu-west-2" => "Europe/London",
    "eu-west-3" => "Europe/Paris",
    "eusc-de-east-1" => "Europe/Berlin",
    "il-central-1" => "Asia/Jerusalem",
    "me-central-1" => "Asia/Dubai",
    "me-south-1" => "Asia/Bahrain",
    "mx-central-1" => "America/Mexico_City",
    "sa-east-1" => "America/Sao_Paulo",
    "us-east-1" => "America/New_York",
    "us-east-2" => "America/New_York",
    "us-gov-east-1" => "America/New_York",
    "us-gov-west-1" => "America/Los_Angeles",
    "us-west-1" => "America/Los_Angeles",
    "us-west-2" => "America/Los_Angeles"
  }

  @doc "Returns `{:ok, zone}`, or `:error` for a region that isn't known."
  def fetch(region), do: Map.fetch(@zones, region)
end
