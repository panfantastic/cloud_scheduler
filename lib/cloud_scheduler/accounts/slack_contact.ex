defmodule CloudScheduler.Accounts.SlackContact do
  @moduledoc """
  Where someone gets their direct messages. Without anything of their own it is the email
  they sign in with. Otherwise it is another email or a member ID, saved only once Slack
  knows it. SPEC.md, section 8.
  """

  require Logger

  alias CloudScheduler.{Accounts, Clock}

  @test "This is a test from the instance scheduler. Warnings before your instances stop will " <>
          "arrive here."

  @doc """
  Checks `text` with Slack and saves it. Returns the person's name there, or nil when they
  typed nothing and their own email isn't on Slack, which is allowed.
  """
  def save(user, text) do
    contact = text |> String.trim() |> presence()

    if contact == nil or contact =~ ~r/\A([^\s@,]+@[^\s@,]+|[A-Za-z0-9]+)\z/,
      do: check(user, contact),
      else: {:error, "Type an email address, or a member ID such as U012AB3CD."}
  end

  defp check(user, contact) do
    case notifier().find(contact || user.email) do
      {:ok, %{id: id, name: name}} -> {:ok, store(user, contact, id), name}
      {:error, :not_found} when contact == nil -> {:ok, store(user, nil, nil), nil}
      {:error, :not_found} -> {:error, "Nothing was saved. " <> unknown(contact)}
      {:error, error} -> {:error, "Nothing was saved. " <> trouble("check this", error)}
    end
  end

  defp trouble(what, error) do
    Logger.warning("Can't #{what} on Slack: #{error}")
    "The app can't #{what} on Slack. Contact support and give them this error. #{error}"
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

  defp unknown(contact) do
    if String.contains?(contact, "@"),
      do: "Nobody on Slack has the email #{contact}. Check it, or use your member ID.",
      else: "Nobody on Slack has the member ID #{contact}. Copy it from your profile again."
  end

  @doc "Sends a message to what is saved, because someone asked for it."
  def test(user) do
    missing = "#{user.email} isn't on Slack"

    case notifier().notify({:user, user.email}, @test) do
      :ok ->
        :ok

      {:error, ^missing} ->
        {:error,
         "Not sent. Slack doesn't know you by what is saved here. Type the email or member ID " <>
           "that you have on Slack, and save it."}

      {:error, error} ->
        {:error, "Not sent. " <> trouble("send this", error)}
    end
  end

  defp notifier, do: Application.fetch_env!(:cloud_scheduler, :notifier)

  defp presence(""), do: nil
  defp presence(text), do: text
end
