defmodule CloudScheduler.Scheduling.Lock do
  @moduledoc """
  Someone can lock an instance while it is on, and then only they can change it. The lock
  is over when the instance stops, unless they have asked to keep it. Admins can still
  change the instance, or end the lock, if they say that they know about it. SPEC.md,
  section 5.
  """

  alias CloudScheduler.{Inventory, Settings}

  @doc """
  What the lock on `instance`, which has `locked_by` loaded, means for `user`: there is
  none, it is their own, or it is someone else's, which only an admin can override.
  """
  def verdict(%{locked_by_id: nil}, _user), do: :open
  def verdict(%{locked_by_id: id}, %{id: id} = user), do: {:own, user}

  def verdict(%{locked_by: holder}, user) do
    if user && Settings.account_admin?(user.email), do: {:admin, holder}, else: {:shut, holder}
  end

  @doc "`:ok`, or why this user can't change the instance now."
  def check(instance, user, override?) do
    case instance |> Ash.load!(:locked_by) |> verdict(user) do
      {:shut, holder} ->
        refuse(
          "#{holder.email} has locked this instance. Ask them to change or unlock it. " <>
            "If you can't reach them, ask support."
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

  @doc "The same, for the instance as it is now."
  def check_instance(instance_id, user, override?),
    do: instance_id |> Inventory.get_instance!() |> check(user, override?)

  @doc "The instance has stopped, or a start of it has failed. Ends a lock that was only until then."
  def stopped(instance_id) do
    instance = Inventory.get_instance!(instance_id)
    if instance.unlock_on_stop, do: clear(instance), else: instance
  end

  @doc "Ends the lock, if there is one."
  def clear(%{locked_by_id: nil} = instance), do: instance
  def clear(instance), do: Inventory.set_lock!(instance, nil, true)

  def refuse(message) do
    {:error, Ash.Error.Action.InvalidArgument.exception(field: :instance_id, message: message)}
  end
end
