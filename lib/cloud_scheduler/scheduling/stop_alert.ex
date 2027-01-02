defmodule CloudScheduler.Scheduling.StopAlert do
  @moduledoc """
  The words of the message before a stop, or about one that is late. SPEC.md, section 6.

  It has the time of the stop and not how long that is away, which is wrong as soon as
  someone reads it late.
  """

  alias CloudScheduler.Accounts.{DirectAdmin, User}
  alias CloudScheduler.Inventory.ListField
  alias CloudScheduler.Notifier.Message
  alias CloudScheduler.Scheduling.{RegionZone, Transitions}
  alias CloudScheduler.Settings

  @doc "For the `:channel`, the `:holder` of the lock or a `:subscriber`. The run has its instance loaded."
  def message(%{instance: instance} = run, whom, now) do
    name = instance.name || instance.external_id
    url = "#{CloudSchedulerWeb.Endpoint.url()}/instances/#{instance.id}"
    time = time(run.stop_at, now, zone(instance.region))
    {title, text, verb} = words(run, whom, time)
    title = "#{name} #{title}"

    %Message{
      title: if(whom == :holder, do: "Your instance #{title}", else: title),
      text: text,
      link: {"#{verb} #{name}", url},
      small: Enum.join([account(instance.account.name) | groups(instance)], ", ")
    }
  end

  defp words(%{late_stop_at: nil, instance: %{locked_by: holder}}, whom, time),
    do: {"stops at #{time}", locked(holder, whom), verb(holder, whom)}

  defp words(run, _whom, time) do
    now = if run.status == :ended, do: "has now stopped", else: "is stopping now"

    late = "It is late because the scheduler was offline or busy."
    late? = Transitions.late?(run, run.late_stop_at)
    {"was due to stop at #{time} and #{now}", if(late?, do: late), "Open"}
  end

  defp locked(nil, :subscriber), do: "You're subscribed."
  defp locked(nil, _whom), do: nil
  defp locked(_holder, :holder), do: "You locked it. Only you or an admin can add time."

  defp locked(%{email: email}, _whom) do
    if DirectAdmin.email?(email),
      do: "Locked by an admin. Only an admin can add time.",
      else: "Locked by #{User.name(email)}. Only #{User.name(email)} or an admin can add time."
  end

  # Most people can't add time to one that someone else has locked.
  defp verb(holder, whom) when holder != nil and whom != :holder, do: "Open"
  defp verb(_holder, _whom), do: "Add time to"

  defp zone(region) do
    case RegionZone.fetch(region) do
      {:ok, zone} -> zone
      :error -> Settings.default_timezone()
    end
  end

  # "18:00 today (London time)"
  defp time(at, now, zone) do
    at = DateTime.shift_zone!(at, zone)
    today = now |> DateTime.shift_zone!(zone) |> DateTime.to_date()
    day = day(DateTime.to_date(at), today)
    "#{Calendar.strftime(at, "%H:%M")} #{day} (#{place(zone)})"
  end

  defp day(date, today) do
    case Date.diff(date, today) do
      0 -> "today"
      1 -> "tomorrow"
      -1 -> "yesterday"
      _longer_ago -> "on #{Calendar.strftime(date, "%-d %B")}"
    end
  end

  defp place(zone) when zone in ["Etc/UTC", "UTC"], do: "UTC"

  defp place(zone) do
    city = zone |> String.split("/") |> List.last() |> String.replace("_", " ")
    "#{city} time"
  end

  defp account(name), do: if(name =~ ~r/\baccount\b/i, do: name, else: "#{name} account")

  # The tags that the list is grouped by. The other things it can be grouped by aren't tags.
  defp groups(instance) do
    for {key, _order} <- Settings.list_layout().groups,
        not ListField.detail?(key),
        value = String.trim(instance.tags[key] || ""),
        value != "",
        do: value
  end
end
