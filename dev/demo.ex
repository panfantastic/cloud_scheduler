defmodule CloudScheduler.Demo do
  @moduledoc """
  Development runs on a made-up cloud, so it never needs or touches AWS. The
  instances live in memory and start afresh with the app.
  """

  use Supervisor

  alias CloudScheduler.{FakeEventSource, FakeNotifier, FakeProvider, Inventory}

  @main "111111111111"
  @lab "222222222222"

  def start_link(_opts), do: Supervisor.start_link(__MODULE__, nil, name: __MODULE__)

  @impl true
  def init(nil) do
    Supervisor.init([FakeProvider, FakeEventSource, FakeNotifier, {Task, &seed/0}],
      strategy: :one_for_one
    )
  end

  defp seed do
    if Inventory.get_account_by_ref!(@main) == nil do
      account(%{
        name: "Main",
        account_ref: @main,
        regions: ["eu-west-1", "eu-west-2"],
        specific_slack_channel: "demo"
      })

      account(%{
        name: "Lab",
        account_ref: @lab,
        regions: ["eu-west-1"]
      })
    end

    put(@main, "eu-west-1", 1, "web-1", :running, %{"environment" => "prod", "client" => "acme"})
    put(@main, "eu-west-1", 2, "web-2", :stopped, %{"environment" => "Prod", "client" => "acme"})
    put(@main, "eu-west-2", 3, "db-1", :running, %{"environment" => "prod", "client" => "globex"})
    put(@main, "eu-west-1", 4, "bastion", :running, %{"environment" => "prod"})
    put(@main, "eu-west-1", 5, "build-1", :stopped, %{"environment" => "dev"})
    put(@main, "eu-west-1", 6, "build-2", :running, %{"environment" => "dev"}, spot?: true)
    put(@main, "eu-west-1", 7, "retired", :running, %{"InstanceScheduler" => "false"})
    put(@lab, "eu-west-1", 8, "sandbox", :stopped, %{"client" => "initech"})
    put(@lab, "eu-west-1", 9, "untagged", :running, %{"InstanceScheduler" => nil})
    Inventory.Poller.poll_all()
    schedule("web-2", %{cron: "0 9 * * 1-5"})
    schedule("build-1", %{cron: "30 8 * * *", run_minutes: 600})

    schedule("sandbox", %{
      start_at:
        DateTime.new!(
          Date.add(DateTime.to_date(CloudScheduler.Clock.now()), 1),
          ~T[10:00:00.000000]
        ),
      run_minutes: 240
    })
  end

  defp schedule(name, attrs) do
    [instance] = Inventory.list_instances!(%{search: name}, load: [:schedules])

    if instance.schedules == [] do
      attrs |> Map.put(:instance_id, instance.id) |> CloudScheduler.Scheduling.create_schedule!()
    end
  end

  defp account(attrs) do
    arn = "arn:aws:iam::#{attrs.account_ref}:role/demo"
    Inventory.create_account!(Map.put(attrs, :role_arn, arn))
  end

  defp put(account, region, n, name, state, tags, attrs \\ []) do
    tags =
      %{"Name" => name, "InstanceScheduler" => "true"}
      |> Map.merge(tags)
      |> Map.reject(fn {_key, value} -> value == nil end)

    id = "i-demo#{n}"
    type = if name =~ "db-", do: "m5.large", else: "t3.micro"
    info = [state: state, instance_type: type, tags: tags] ++ attrs
    FakeProvider.put_instance(account, region, id, info)
  end
end
