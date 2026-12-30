defmodule CloudScheduler.EventSource do
  @moduledoc """
  Delivers news that an instance changed. An event is a prompt to look at the
  instance, not the truth about it, and may arrive twice or out of order.

  A message is delivered again until it is deleted, so delete it only after
  handling it.
  """

  defmodule Event do
    @moduledoc """
    One message. It is about one instance, unless its kind is `:other`: then it only has a
    receipt and a message ID for certain.

    `detail` is what it says: the new state, or the tags that changed. `message_id` is the
    same each time that the queue delivers it.
    """

    @type t :: %__MODULE__{
            receipt: String.t(),
            message_id: String.t(),
            kind: :state_change | :tag_change | :other,
            account_ref: String.t() | nil,
            region: String.t() | nil,
            instance_id: String.t() | nil,
            at: DateTime.t() | nil,
            detail: String.t() | nil
          }

    @enforce_keys [:receipt, :message_id, :kind]
    defstruct @enforce_keys ++ [:account_ref, :region, :instance_id, :at, :detail]
  end

  defmodule Queue do
    @moduledoc """
    A queue with its ARN. It belongs to an account, which is read with that account's
    role, or it is a central one that the app reads as itself.
    """

    @type t :: %__MODULE__{arn: String.t(), account: struct() | nil, region: String.t() | nil}

    @enforce_keys [:arn]
    defstruct [:arn, :account, :region]
  end

  @doc "Where events come from: `SQSEventSource`, or a fake in development and tests."
  def impl, do: Application.fetch_env!(:cloud_scheduler, :event_source)

  @doc "Like the callback of the same name, on the source in use."
  def receive_events(queue) do
    result = try_receive(queue)
    outcome = if match?({:ok, _events}, result), do: :ok, else: :error
    CloudScheduler.Metrics.count(:queue_reads_total, [queue.arn, outcome])
    result
  end

  defp try_receive(queue) do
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

  @doc "Like the callback of the same name, on the source in use."
  def check(queue) do
    impl().check(queue)
  catch
    kind, reason -> {:error, Exception.format_banner(kind, reason, __STACKTRACE__)}
  end

  @callback receive_events(Queue.t()) :: {:ok, [Event.t()]} | {:error, String.t()}
  @doc "Whether the queue can be read, without taking anything from it."
  @callback check(Queue.t()) :: :ok | {:error, String.t()}
  @callback delete_event(Queue.t(), Event.t()) :: :ok | {:error, String.t()}
end
