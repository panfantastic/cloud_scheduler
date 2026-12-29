defmodule CloudScheduler.Notifier do
  @moduledoc "Sends a message to a person or a channel."

  @type target :: {:user, email :: String.t()} | {:channel, String.t()}

  @callback notify(target(), message :: String.t()) :: :ok | {:error, String.t()}

  @doc "Finds a person by their email or their ID there."
  @callback find(email_or_id :: String.t()) ::
              {:ok, %{id: String.t(), name: String.t()}} | {:error, :not_found | String.t()}
end
