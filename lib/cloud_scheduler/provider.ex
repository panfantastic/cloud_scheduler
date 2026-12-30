defmodule CloudScheduler.Provider do
  @moduledoc """
  What the app needs from a cloud. Each cloud is one module with this behaviour.

  `start/1` and `stop/1` return `:ok` when the cloud accepted the request, which
  doesn't mean that the instance has reached the new state.
  """

  alias CloudScheduler.Metrics
  alias CloudScheduler.Provider.InstanceInfo

  @typedoc "An account, or anything with its `account_ref`."
  @type account :: %{:account_ref => String.t(), optional(any) => any}

  @typedoc "An instance with its account loaded."
  @type instance :: %{
          :external_id => String.t(),
          :region => String.t(),
          :account => account(),
          optional(any) => any
        }

  @type error :: {:error, :not_found | String.t()}

  @doc "Like the callback of the same name, on the cloud in use."
  def list_instances(account, region), do: counted(account, :list_instances, [account, region])

  @doc "Like the callback of the same name, on the cloud in use."
  def get_instance(instance), do: counted(instance.account, :get_instance, [instance])

  @doc "Like the callback of the same name, on the cloud in use."
  def start(instance), do: counted(instance.account, :start, [instance])

  @doc "Like the callback of the same name, on the cloud in use."
  def stop(instance), do: counted(instance.account, :stop, [instance])

  @doc "Like the callback of the same name, on the cloud in use."
  def renew_credentials(account), do: call(:renew_credentials, [account])

  defp counted(account, name, args) do
    result = call(name, args)
    # That an instance isn't there is an answer too.
    failed? = match?({:error, error} when error != :not_found, result)
    outcome = if failed?, do: :error, else: :ok
    Metrics.count(:aws_requests_total, [account.account_ref, name, outcome])
    result
  end

  # A library that breaks is one more way for a call to fail.
  defp call(name, args) do
    apply(impl(), name, args)
  catch
    kind, reason -> {:error, Exception.format_banner(kind, reason, __STACKTRACE__)}
  end

  @callback list_instances(account(), region :: String.t()) ::
              {:ok, [InstanceInfo.t()]} | error()
  @callback get_instance(instance()) :: {:ok, InstanceInfo.t()} | error()
  @callback start(instance()) :: :ok | error()
  @callback stop(instance()) :: :ok | error()

  @doc "Forgets any credentials kept for the account, so that the next call gets new ones."
  @callback renew_credentials(account()) :: :ok | error()

  @doc "The cloud in use: `EC2Provider`, or a fake in development and tests."
  def impl, do: Application.fetch_env!(:cloud_scheduler, :provider)

  defmodule InstanceInfo do
    @moduledoc "One instance as its cloud reports it."

    @type state :: :pending | :running | :stopping | :stopped | :shutting_down | :terminated

    @type t :: %__MODULE__{
            external_id: String.t(),
            region: String.t(),
            state: state(),
            instance_type: String.t() | nil,
            tags: %{String.t() => String.t()},
            root_device_type: :ebs | :instance_store,
            spot?: boolean()
          }

    @enforce_keys [:external_id, :region, :state]
    defstruct [
      :external_id,
      :region,
      :state,
      :instance_type,
      tags: %{},
      root_device_type: :ebs,
      spot?: false
    ]
  end
end
