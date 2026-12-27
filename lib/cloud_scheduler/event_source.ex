defmodule CloudScheduler.EventSource do
  @moduledoc """
  Delivers news that an instance changed. An event is a prompt to look at the
  instance, not the truth about it, and may arrive twice or out of order.

  A message is delivered again until it is deleted, so delete it only after
  handling it.
  """

  defmodule Event do
    @moduledoc "One message about one instance."

    @type t :: %__MODULE__{
            receipt: String.t(),
            kind: :state_change | :tag_change,
            account_ref: String.t(),
            region: String.t(),
            instance_id: String.t(),
            at: DateTime.t()
          }

    @enforce_keys [:receipt, :kind, :account_ref, :region, :instance_id, :at]
    defstruct @enforce_keys
  end

  @doc "Where events come from: `SQSEventSource`, or a fake in development and tests."
  def impl, do: Application.fetch_env!(:cloud_scheduler, :event_source)

  @doc "Like the callback of the same name, on the source in use."
  def receive_events(queue) do
    impl().receive_events(queue)
  catch
    # A library that breaks is one more way for a call to fail.
    kind, reason -> {:error, Exception.format_banner(kind, reason, __STACKTRACE__)}
  end

  @doc "Like the callback of the same name, on the source in use."
  def delete_event(queue, event) do
    impl().delete_event(queue, event)
  catch
    kind, reason -> {:error, Exception.format_banner(kind, reason, __STACKTRACE__)}
  end

  @callback receive_events(queue :: String.t()) :: {:ok, [Event.t()]} | {:error, String.t()}
  @callback delete_event(queue :: String.t(), Event.t()) :: :ok | {:error, String.t()}
end
