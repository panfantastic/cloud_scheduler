defmodule CloudScheduler.Configuration do
  @moduledoc """
  The settings that can be changed while the app runs, by the people who can open the
  accounts. The database keeps every change, and `CloudScheduler.Settings` has the values.
  """

  use Ash.Domain, otp_app: :cloud_scheduler

  alias CloudScheduler.{AlertChannels, Clock, Inventory, Repo, Settings}
  alias CloudScheduler.Inventory.ListLayout
  alias CloudScheduler.Configuration.{Rules, SettingChange}

  resources do
    resource SettingChange do
      define :list_changes, action: :latest_first
      define :create_change, action: :create
    end
  end

  @slack [:default_slack_channel, :channel_tag_key, :silence_tag_key]

  defdelegate names, to: Rules

  def child_spec(_opts),
    do: %{id: __MODULE__, start: {__MODULE__, :start_link, []}}

  @doc "Loads what was saved, before anything that uses a setting starts."
  def start_link do
    :ok = load()
    :ignore
  end

  @doc "Puts the saved values in the place of those from the environment."
  def load do
    latest = Enum.uniq_by(list_changes!(), & &1.name)
    for %{name: name, value: value} <- latest, do: put(name, value)
    :ok
  end

  defp put(:default_timezone, value),
    do: Application.put_env(:cloud_scheduler, :default_timezone, value)

  defp put(:default_slack_channel, value) do
    channel = AlertChannels.clean(value)
    Application.put_env(:cloud_scheduler, :default_slack_channel, channel)
  end

  defp put(name, value) when name in [:channel_tag_key, :silence_tag_key],
    do: Application.put_env(:cloud_scheduler, name, Rules.tag_key(value))

  defp put(:list_layout, value) do
    {:ok, layout} = ListLayout.decode(value)
    Application.put_env(:cloud_scheduler, :list_layout, layout)
  end

  defp put(name, value),
    do: Application.put_env(:cloud_scheduler, name, String.to_integer(value))

  @doc "Every setting as text, by name."
  def current do
    Map.new(names(), &{&1, to_string(Application.fetch_env!(:cloud_scheduler, &1))})
  end

  @doc "What is wrong with each of these, by name, together with the settings as they are."
  def errors(changes) do
    case Rules.read(Map.merge(current(), changes)) do
      {:ok, _values} -> %{}
      {:error, errors} -> errors
    end
  end

  @doc """
  Saves all of these or none. `changes` has text by name. Returns `:ok`,
  `{:error, :forbidden}` or `{:error, errors}` with a message by name.
  """
  def change(changes, user) do
    if unknown = Enum.find(Map.keys(changes), &(&1 not in names())) do
      raise ArgumentError, "#{inspect(unknown)} can't be changed in the app"
    end

    if user != nil and Settings.account_admin?(user.email),
      do: save(changes, user),
      else: {:error, :forbidden}
  end

  @doc """
  Saves how the instances list is arranged. `seen` is what the user was shown as saved, if
  that matters. Returns `:ok`, `{:error, :forbidden}`, or `{:error, :changed}` when someone
  else has saved another arrangement since.
  """
  def change_list(%ListLayout{} = layout, user, seen \\ nil) do
    if user != nil and Settings.account_admin?(user.email),
      do: save_list(layout, user, seen),
      else: {:error, :forbidden}
  end

  defp save_list(layout, user, seen) do
    saved =
      Repo.transact(fn ->
        :ok = load()
        current = ListLayout.encode(Settings.list_layout())
        value = ListLayout.encode(layout)

        if seen != nil and ListLayout.encode(seen) != current do
          {:error, :changed}
        else
          if value != current, do: record(:list_layout, current, value, user)
          :ok = load()
          {:ok, :saved}
        end
      end)

    with {:ok, :saved} <- saved, do: Inventory.broadcast_change()
  end

  @doc """
  The tags that named a channel when each account had its own, as text, if they differed when
  the app was updated and nobody has chosen one since. Otherwise nil.
  """
  def mixed_channel_tags do
    case list_changes!(query: [filter: [name: :channel_tag_key], limit: 1]) do
      [%{changed_by_id: nil, value: "", old_value: tags}] -> tags
      _chosen -> nil
    end
  end

  @doc "Chooses that no tag names a channel, when the accounts had different ones."
  def use_no_channel_tag(user) do
    if user != nil and Settings.account_admin?(user.email) do
      # Someone else may choose one meanwhile, and then that counts.
      {:ok, _} =
        Repo.transact(fn ->
          if mixed_channel_tags(), do: record(:channel_tag_key, "", "", user)
          {:ok, :done}
        end)

      Inventory.broadcast_change()
    else
      {:error, :forbidden}
    end
  end

  defp record(name, old_value, value, user) do
    create_change!(%{
      name: name,
      old_value: old_value,
      value: value,
      changed_by_id: user.id,
      changed_at: Clock.now()
    })
  end

  # The database has one connection, so two of these never overlap.
  defp save(changes, user) do
    saved =
      Repo.transact(fn ->
        :ok = load()
        current = current()

        # These have nothing to do with the others, which the environment can have wrong.
        alone? = Map.keys(changes) -- @slack == []
        texts = if alone?, do: changes, else: Map.merge(current, changes)

        with {:ok, values} <- Rules.read(texts) do
          for {name, value} <- values, to_string(value) != current[name] do
            record(name, current[name], to_string(value), user)
          end

          # In here, so that two who save at once can't put an older value in use.
          :ok = load()
          {:ok, :saved}
        end
      end)

    with {:ok, :saved} <- saved do
      Inventory.broadcast_change()
      :ok
    end
  end

  @doc "The latest changes first."
  def history(query \\ [limit: 50]), do: list_changes!(query: query)
end
