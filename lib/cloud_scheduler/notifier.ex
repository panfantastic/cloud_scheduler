defmodule CloudScheduler.Notifier do
  @moduledoc "Sends a message to a person or a channel."

  defmodule Message do
    @moduledoc """
    A message in parts, each on its own line. The title is bold, and is what a notification
    shows. The link is its words and its URL, and the last line is in small text.
    """
    @enforce_keys [:title, :link, :small]
    defstruct [:title, :text, :link, :small]

    @type t :: %__MODULE__{
            title: String.t(),
            text: String.t() | nil,
            link: {words :: String.t(), url :: String.t()},
            small: String.t()
          }

    @doc "All of it as text, for the log."
    def to_text(text) when is_binary(text), do: text

    def to_text(%{link: {words, url}} = message) do
      [message.title, message.text, "#{words}: #{url}", message.small]
      |> Enum.reject(&is_nil/1)
      |> Enum.join(" | ")
    end
  end

  alias CloudScheduler.Metrics

  @type target :: {:user, email :: String.t()} | {:channel, String.t()}

  @typedoc "It may be sent in so many milliseconds, and the error says why not now."
  @type busy :: {:busy, non_neg_integer(), String.t()}

  @callback notify(target(), message :: String.t() | Message.t()) ::
              :ok | {:error, String.t()} | busy()

  @doc "Like the callback `notify/2`, on the one in use: `SlackNotifier`, or a fake in development and tests."
  @spec send_message(target(), String.t() | Message.t()) :: :ok | {:error, String.t()}
  def send_message({to, _name} = target, message) do
    with {:busy, _ms, error} <- try_message(target, message) do
      Metrics.count(:slack_messages_total, [to, :failed])
      {:error, error}
    end
  end

  @doc "Like `send_message/2`, for those who can wait for their turn and try again."
  @spec try_message(target(), String.t() | Message.t()) :: :ok | {:error, String.t()} | busy()
  def try_message({to, _name} = target, message) do
    result = Application.fetch_env!(:cloud_scheduler, :notifier).notify(target, message)

    case result do
      :ok -> Metrics.count(:slack_messages_total, [to, :sent])
      {:error, _why} -> Metrics.count(:slack_messages_total, [to, :failed])
      {:busy, _ms, _why} -> :not_over_yet
    end

    result
  catch
    kind, reason ->
      Metrics.count(:slack_messages_total, [to, :failed])
      :erlang.raise(kind, reason, __STACKTRACE__)
  end

  @doc "Finds a person by their email or their ID there."
  @callback find(email_or_id :: String.t()) ::
              {:ok, %{id: String.t(), name: String.t()}} | {:error, :not_found | String.t()}
end
