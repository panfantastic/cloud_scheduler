defmodule CloudScheduler.Accounts.DirectAdmin do
  @moduledoc """
  How someone who connects straight from an admin network is recorded. They have no
  email, so their address takes its place, as in `direct-admin@192.0.2.7`.

  `CloudSchedulerWeb.SignIn` lets nobody else have such an email.
  """

  @prefix "direct-admin@"

  def email(address), do: @prefix <> address

  def email?(email),
    do: email |> String.trim() |> String.downcase() |> String.starts_with?(@prefix)
end
