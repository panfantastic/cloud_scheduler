defmodule CloudScheduler.SlackNotifier do
  @moduledoc """
  Sends messages with a Slack app's bot token. SPEC.md, section 6.

  https://docs.slack.dev/reference/methods/chat.postMessage
  https://docs.slack.dev/reference/methods/users.lookupByEmail
  """
  @behaviour CloudScheduler.Notifier

  alias CloudScheduler.{Accounts, Clock, Settings}

  @api "https://slack.com/api/"
  @look_again_seconds 24 * 60 * 60

  @impl true
  def notify({:channel, channel}, message), do: explain(post(channel, message))

  def notify({:user, email}, message) do
    # Someone who has never opened the app has no record, and is just looked up.
    user = Accounts.get_user!(email, not_found_error?: false)

    with {:ok, id} <- slack_id(user, email),
         {:error, code} <- post(id, message) do
      # The ID may be out of date, so the next message looks it up again.
      if user, do: Accounts.remember_slack!(user, nil, nil)
      explain({:error, code})
    else
      :ok -> :ok
      error -> explain(error)
    end
  end

  defp slack_id(%{slack_user_id: id}, _email) when is_binary(id), do: {:ok, id}

  defp slack_id(user, email) do
    if user && user.slack_checked_at &&
         DateTime.diff(Clock.now(), user.slack_checked_at) < @look_again_seconds,
       do: {:not_on_slack, email},
       else: look_up(user, email)
  end

  defp look_up(user, email) do
    query = URI.encode_query(email: email)

    case call(:get, "users.lookupByEmail?" <> query, "", []) do
      {:ok, %{"user" => %{"id" => id}}} ->
        if user, do: Accounts.remember_slack!(user, id, Clock.now())
        {:ok, id}

      {:error, "users_not_found"} ->
        if user, do: Accounts.remember_slack!(user, nil, Clock.now())
        {:not_on_slack, email}

      {:ok, _other} ->
        {:error, "an answer without a user"}

      error ->
        error
    end
  end

  defp post(channel, message) do
    body = %{channel: channel, text: escape(message), unfurl_links: false, unfurl_media: false}
    headers = [{"content-type", "application/json; charset=utf-8"}]

    with {:ok, _reply} <- call(:post, "chat.postMessage", Jason.encode!(body), headers), do: :ok
  end

  defp call(method, path, body, headers) do
    {client, options} = Application.fetch_env!(:cloud_scheduler, :slack_http_client)
    headers = [{"authorization", "Bearer #{Settings.slack_bot_token()}"} | headers]

    case client.request(method, @api <> path, body, headers, options) do
      {:ok, %{status_code: 200, body: body}} ->
        case Jason.decode(body) do
          {:ok, %{"ok" => true} = reply} -> {:ok, reply}
          {:ok, %{"error" => code}} -> {:error, code}
          _other -> {:error, "HTTP status 200 with an answer that makes no sense"}
        end

      {:ok, %{status_code: status}} ->
        {:error, "HTTP status #{status}"}

      {:error, %{__exception__: true} = error} ->
        {:error, Exception.message(error)}

      {:error, reason} ->
        {:error, inspect(reason)}
    end
  end

  defp explain(:ok), do: :ok
  defp explain({:not_on_slack, email}), do: {:error, "#{email} isn't on Slack"}

  # The error is shown on the page, so the token must never be in it.
  defp explain({:error, code}) do
    {:error, "Slack: " <> String.replace(code, Settings.slack_bot_token(), "(token hidden)")}
  end

  # https://docs.slack.dev/messaging/formatting-message-text
  defp escape(text) do
    text
    |> String.replace("&", "&amp;")
    |> String.replace("<", "&lt;")
    |> String.replace(">", "&gt;")
  end
end
