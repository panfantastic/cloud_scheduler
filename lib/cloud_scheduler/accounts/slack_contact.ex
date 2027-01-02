defmodule CloudScheduler.Accounts.SlackContact do
  @moduledoc """
  Where someone gets their direct messages. Without anything of their own it is the email
  they sign in with. Otherwise it is another email or a member ID, saved only once Slack
  knows it. SPEC.md, section 8.
  """

  require Logger

  alias CloudScheduler.{Accounts, Clock, Notifier}
  alias CloudScheduler.Accounts.User

  @test "This is a test from the instance scheduler. Messages before an instance that you " <>
          "locked or subscribed to stops will arrive here."

  @doc "Who Slack says they are now, by what is saved."
  @spec look(%User{}) :: {:ok, String.t()} | {:error, :not_found | String.t()}
  def look(user) do
    case notifier().find(shown(user)) do
      {:ok, %{id: id, name: name}} ->
        Accounts.remember_slack(user, user.slack_contact, id, Clock.now())
        {:ok, name}

      {:error, :not_found} ->
        {:error, :not_found}

      {:error, error} ->
        {:error, trouble("The app can't reach Slack.", error)}
    end
  end

  @doc "What to show as theirs: the email they sign in with, if they saved nothing else."
  def shown(user), do: user.slack_contact || user.email

  @doc """
  Looks up `text`, saves it and sends a test, or changes nothing if Slack doesn't know it.
  Returns the user, their name there, and nil or why the test wasn't sent. An empty text is
  the email they sign in with.
  """
  @spec connect(%User{}, String.t()) ::
          {:ok, %User{}, String.t(), String.t() | nil} | {:error, :not_found | String.t()}
  def connect(user, text) do
    contact = String.trim(text)
    contact = if String.downcase(contact) in ["", user.email], do: nil, else: contact

    if contact == nil or contact =~ ~r/\A([^\s@,]+@[^\s@,]+|[A-Za-z0-9]+)\z/,
      do: find(user, contact),
      else: {:error, "Type an email address, or a member ID such as U012AB3CD."}
  end

  defp find(user, contact) do
    case notifier().find(contact || user.email) do
      {:ok, %{id: id, name: name}} ->
        user = store(user, contact, id)
        {:ok, user, name, test(user)}

      {:error, :not_found} ->
        {:error, :not_found}

      {:error, error} ->
        {:error, trouble("The app can't check this on Slack.", error)}
    end
  end

  defp trouble(what, error) do
    Logger.warning("#{what} #{error}")
    "#{what} Contact support and give them this error. #{error}"
  end

  defp store(user, contact, id) do
    # As it is now, so that a page opened long ago still writes every field.
    user = Accounts.get_user!(user.email)

    Accounts.set_slack!(user, %{
      slack_contact: contact,
      slack_user_id: id,
      slack_checked_at: Clock.now()
    })
  end

  # Also in a dry run, because someone asked for it.
  defp test(user) do
    case Notifier.send_message({:user, user.email}, @test) do
      :ok -> nil
      {:error, error} -> trouble("The test wasn't sent.", error)
    end
  end

  defp notifier, do: Application.fetch_env!(:cloud_scheduler, :notifier)
end
