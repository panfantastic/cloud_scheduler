defmodule CloudScheduler.Scheduling.Lock do
  @moduledoc """
  Someone can lock an instance while it is on, and then only they can change it. The lock
  is part of the run, so it is over when the instance stops. Admins can still change it,
  if they say that they know about the lock. SPEC.md, section 5.
  """

  alias CloudScheduler.{Scheduling, Settings}

  @doc """
  What the lock on `run`, which has `locked_by` loaded, means for `user`: there is none, it
  is their own, or it is someone else's, which only an admin can override.
  """
  def verdict(nil, _user), do: :open
  def verdict(%{locked_by_id: nil}, _user), do: :open
  def verdict(%{locked_by_id: id}, %{id: id} = user), do: {:own, user}

  def verdict(%{locked_by: holder}, user) do
    if user && Settings.account_admin?(user.email), do: {:admin, holder}, else: {:shut, holder}
  end

  @doc "`:ok`, or why this user can't change the instance now."
  def check(run, user, override?) do
    case run |> with_holder() |> verdict(user) do
      {:shut, holder} ->
        refuse(
          "#{holder.email} has locked this instance. Ask them to change or unlock it. " <>
            "If you can't reach them, ask support."
        )

      {:admin, holder} when override? == :never ->
        refuse(
          "#{holder.email} has locked this instance. Only they can unlock it, and otherwise " <>
            "the lock is over when the instance stops."
        )

      {:admin, holder} when override? != true ->
        refuse(
          "#{holder.email} has locked this instance. If you want to change it anyway, press " <>
            "the button again and confirm. Over the API, set override_lock to true."
        )

      _allowed ->
        :ok
    end
  end

  @doc "The same, for whatever run the instance has now."
  def check_instance(instance_id, user, override?),
    do: instance_id |> Scheduling.get_open_run!() |> check(user, override?)

  defp with_holder(nil), do: nil
  defp with_holder(run), do: Ash.load!(run, :locked_by)

  def refuse(message) do
    {:error, Ash.Error.Action.InvalidArgument.exception(field: :instance_id, message: message)}
  end
end
