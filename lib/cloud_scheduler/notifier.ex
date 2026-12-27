defmodule CloudScheduler.Notifier do
  @moduledoc "Sends a message to a person or a channel."

  @type target :: {:user, email :: String.t()} | {:channel, String.t()}

  @callback notify(target(), message :: String.t()) :: :ok | {:error, String.t()}
end
