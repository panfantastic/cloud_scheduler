defmodule CloudScheduler.Scheduling.Subscriptions do
  @moduledoc """
  People can subscribe to an instance, and then they get a direct message before it stops,
  like whoever has locked it. It keeps nobody else from changing the instance. SPEC.md,
  section 5.
  """

  require Ash.Query

  alias CloudScheduler.{Accounts, Clock, Inventory, Repo, Scheduling, Settings}
  alias CloudScheduler.Accounts.{DirectAdmin, SlackContact}
  alias CloudScheduler.Inventory.Subscription
  alias CloudScheduler.Scheduling.{Commands, Lock, PersonalAlert}

  @set_up "Set up direct messages on your Account page first."
  @nobody "Only someone who is signed in can get direct messages."

  @doc """
  `:ok`, or why this person can't get a direct message: `{:error, :set_up}` until they have set
  that up on their Account page, or else `{:error, text}`. Someone who was never looked up may
  well be found, so that counts as `:ok`.
  """
  def reachable(nil), do: {:error, @nobody}

  def reachable(user) do
    cond do
      DirectAdmin.email?(user.email) -> {:error, @nobody}
      Settings.slack_bot_token() == nil -> {:error, :set_up}
      user.slack_user_id == nil and user.slack_checked_at != nil -> {:error, :set_up}
      true -> :ok
    end
  end

  def subscribe(args, user) do
    with :ok <- found(user) do
      change(args, user, fn instance ->
        with :ok <- Commands.can_control(instance) do
          # Whoever subscribes expects a message, also if they had one about the same stop. The
          # holder of the lock has that promise already.
          if instance.locked_by_id == user.id or mine(instance.id, user),
            do: Scheduling.forget_untold(instance.id, user.id),
            else: forget_before_stop(instance.id, user.id)

          Inventory.create_subscription(%{instance_id: instance.id, user_id: user.id})
        end
      end)
    end
  end

  # Asked once, before the first promise of a message. If the answer doesn't come, the message
  # itself can still arrive.
  defp found(user) do
    user = user && Accounts.get_user!(user.email)

    with :ok <- reachable(user),
         %{slack_user_id: nil} <- user,
         {:error, :not_found} <- SlackContact.look(user) do
      Accounts.remember_slack(user, user.slack_contact, nil, Clock.now())
      Lock.refuse(@set_up)
    else
      {:error, :set_up} -> Lock.refuse(@set_up)
      {:error, @nobody} -> Lock.refuse(@nobody)
      _found_or_no_answer -> :ok
    end
  end

  def unsubscribe(args, user) do
    change(args, user, fn instance ->
      with %{} = subscription <- mine(instance.id, user),
           do: Inventory.delete_subscription!(subscription)

      if user && instance.locked_by_id != user.id,
        do: forget_late(instance.id, user.id)

      {:ok, nil}
    end)
  end

  @doc "Whether the subscription ends when the instance next stops."
  def set_end_on_stop(args, user) do
    change(args, user, fn instance ->
      case mine(instance.id, user) do
        nil ->
          Lock.refuse("You aren't subscribed to this instance, so there is nothing to change.")

        mine ->
          Inventory.set_end_on_stop(mine, args.unsubscribe_on_stop)
      end
    end)
  end

  defp change(args, user, fun) do
    result =
      Repo.transact(fn ->
        with {:ok, instance} <- Inventory.get_instance(args.instance_id),
             {:ok, _done} <- fun.(instance),
             do: {:ok, instance}
      end)

    with {:ok, instance} <- result do
      Inventory.broadcast_change()
      Ash.load(instance, [:subscribed, :unsubscribe_on_stop], actor: user)
    end
  end

  @doc "This user's own subscription, or nil."
  def mine(_instance_id, nil), do: nil
  def mine(instance_id, user), do: Inventory.get_subscription!(instance_id, user.id)

  @doc "The instance has stopped. Ends those that were only until then."
  def stopped(instance_id), do: instance_id |> of() |> Ash.Query.filter(end_on_stop) |> remove()

  @doc "Ends them all, because the app can do nothing with the instance any more."
  def clear(instance_id), do: instance_id |> of() |> remove()

  defp of(instance_id), do: Ash.Query.filter(Subscription, instance_id == ^instance_id)

  defp remove(query) do
    Ash.bulk_destroy!(query, :destroy, %{}, strategy: [:atomic, :atomic_batches, :stream])
    :ok
  end

  @doc "Another stop is news to everyone."
  def forget(run_id), do: PersonalAlert |> Ash.Query.filter(run_id == ^run_id) |> remove()

  @doc """
  They lock it or subscribe, so why they couldn't be told before no longer counts. What they are
  still to be told about a stop that has begun stays.
  """
  def forget_untold(instance_id, user_id),
    do: instance_id |> untold(user_id) |> Ash.Query.filter(is_nil(late_as)) |> remove()

  defp forget_before_stop(instance_id, user_id) do
    PersonalAlert
    |> Ash.Query.filter(
      run.instance_id == ^instance_id and user_id == ^user_id and is_nil(late_as)
    )
    |> remove()
  end

  # Whoever unsubscribes isn't told about a stop that has begun either, unless that is for
  # their lock.
  defp forget_late(instance_id, user_id) do
    instance_id
    |> untold(user_id)
    |> Ash.Query.filter(is_nil(late_as) or late_as == :subscriber)
    |> remove()
  end

  defp untold(instance_id, user_id) do
    Ash.Query.filter(
      PersonalAlert,
      run.instance_id == ^instance_id and user_id == ^user_id and is_nil(told_at)
    )
  end
end
