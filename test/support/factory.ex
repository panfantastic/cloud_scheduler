defmodule CloudScheduler.Factory do
  @moduledoc "Accounts, and instances in the fake cloud."

  alias CloudScheduler.{FakeProvider, Inventory}

  @main "111111111111"

  def account(attrs \\ []) do
    ref = Keyword.get(attrs, :account_ref, @main)

    %{
      name: "Main",
      account_ref: ref,
      role_arn: "arn:aws:iam::#{ref}:role/scheduler",
      regions: ["eu-west-1"]
    }
    |> Map.merge(Map.new(attrs))
    |> Inventory.create_account!()
  end

  @doc """
  Puts an instance in the fake cloud, managed and named after its ID unless
  `tags` say otherwise. A tag of `nil` is left out.
  """
  def cloud_instance(id, attrs \\ []) do
    {ref, attrs} = Keyword.pop(attrs, :account_ref, @main)
    {region, attrs} = Keyword.pop(attrs, :region, "eu-west-1")
    {tags, attrs} = Keyword.pop(attrs, :tags, %{})

    tags =
      %{"Name" => id, "InstanceScheduler" => "true"}
      |> Map.merge(tags)
      |> Map.reject(fn {_key, value} -> value == nil end)

    FakeProvider.put_instance(ref, region, id, [tags: tags] ++ attrs)
  end

  @doc "The app's record of an instance, or nil."
  def seen(id) do
    CloudScheduler.Inventory.Instance
    |> Ash.read!()
    |> Enum.find(&(&1.external_id == id))
  end

  def user(email \\ "sam@example.com"), do: CloudScheduler.Accounts.sign_in!(email)

  @doc "A schedule for an instance the app has seen, at 09:00 UTC every day unless told otherwise. A nil is left out."
  def schedule(id, attrs \\ [], user \\ user()) do
    %{instance_id: seen(id).id, cron: "0 9 * * *", timezone: "Etc/UTC", run_minutes: 180}
    |> Map.merge(Map.new(attrs))
    |> Map.reject(fn {_key, value} -> value == nil end)
    |> CloudScheduler.Scheduling.create_schedule!(actor: user)
  end

  @doc "Every run of an instance, oldest first."
  def runs(id) do
    seen(id).id
    |> CloudScheduler.Scheduling.list_runs!(
      load: [:last_touched_by, power_actions: :requested_by]
    )
    |> Enum.reverse()
  end

  @doc "The run that is open, or nil."
  def open_run(id), do: Enum.find(runs(id), &(&1.ended_at == nil))

  @doc "What became of someone's direct message about the latest run's stop, or nil."
  def personal_alert(id, email \\ "sam@example.com") do
    run = id |> runs() |> List.last() |> Ash.load!(personal_alerts: :user)
    Enum.find(run.personal_alerts, &(&1.user.email == email))
  end

  @doc "Whether they have been told of it."
  def told?(id, email \\ "sam@example.com"),
    do: match?(%{told_at: %DateTime{}}, personal_alert(id, email))

  @doc "Why they couldn't be told so far, or nil."
  def dm_error(id, email \\ "sam@example.com"),
    do: with(%{error: error} <- personal_alert(id, email), do: error)

  @doc "Sets the clock to a time on 5 January 2026, in UTC."
  def at(time) do
    CloudScheduler.FakeClock.set(utc(time))
  end

  def utc(time), do: DateTime.new!(~D[2026-01-05], Time.from_iso8601!(time <> ":00.000000"))

  @doc "Lets time pass until `time`, with a tick every minute, the last one included."
  def tick_until(time) do
    if DateTime.before?(CloudScheduler.FakeClock.now(), utc(time)) do
      CloudScheduler.FakeClock.advance(minute: 1)
      CloudScheduler.Tick.run()
      tick_until(time)
    end
  end

  @doc "When each start or stop was sent, such as `[\"18:00\"]`."
  def sent(call) do
    for %{at: at} <- CloudScheduler.FakeProvider.calls(call), do: Calendar.strftime(at, "%H:%M")
  end

  @doc "An event arrives for an instance in the main account, and is handled."
  def event_arrives(id, opts \\ []) do
    {region, opts} = Keyword.pop(opts, :region, "eu-west-1")
    event = CloudScheduler.FakeEventSource.event(@main, region, id, opts)
    CloudScheduler.FakeEventSource.send_events("queue", [event])
    {:ok, _count} = CloudScheduler.Inventory.Events.handle_batch(queue())
  end

  @doc "A queue for every account, with this for its ARN."
  def queue(arn \\ "queue"), do: %CloudScheduler.EventSource.Queue{arn: arn}

  def listed(args \\ %{}), do: Enum.map(Inventory.list_instances!(args), & &1.external_id)

  @doc "What an upgrade leaves when the accounts had different tags for a channel."
  def tags_differed do
    CloudScheduler.Configuration.create_change!(%{
      name: :channel_tag_key,
      old_value: "slack (Main), channel (Second)",
      value: "",
      changed_at: CloudScheduler.Clock.now()
    })
  end

  def put_setting(key, value) do
    old = Application.fetch_env!(:cloud_scheduler, key)
    Application.put_env(:cloud_scheduler, key, value)
    ExUnit.Callbacks.on_exit(fn -> Application.put_env(:cloud_scheduler, key, old) end)
  end
end
