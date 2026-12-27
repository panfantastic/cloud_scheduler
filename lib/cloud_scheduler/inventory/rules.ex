defmodule CloudScheduler.Inventory.Rules do
  @moduledoc "Which instances the app may start and stop. SPEC.md, section 3."

  alias CloudScheduler.Provider.InstanceInfo
  alias CloudScheduler.Settings

  @doc "Whether the tag that puts an instance under the scheduler is turned on."
  def managed?(tags) do
    case tags[Settings.managed_tag_key()] do
      nil -> false
      value -> String.downcase(value) in Settings.managed_tag_values()
    end
  end

  @doc "False for the kinds that can't be stopped, or that something else would restart."
  def controllable?(%InstanceInfo{} = info) do
    info.root_device_type == :ebs and not info.spot? and
      not Map.has_key?(info.tags, "aws:autoscaling:groupName")
  end
end
