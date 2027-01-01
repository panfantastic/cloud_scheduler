defmodule CloudScheduler.SlackNotifier do
  @moduledoc """
  Sends messages with a Slack app's bot token. SPEC.md, section 6.

  https://docs.slack.dev/reference/methods/chat.postMessage
  https://docs.slack.dev/reference/methods/users.lookupByEmail
  https://docs.slack.dev/reference/methods/users.info
  """
  @behaviour CloudScheduler.Notifier

  alias CloudScheduler.{Accounts, Clock, Settings}
  alias CloudScheduler.Notifier.Message

  @api "https://slack.com/api/"
  @nobody ["users_not_found", "user_not_found", "user_not_visible"]
  @busy ["rate_limited", "ratelimited"]
  # What can mean that an ID is out of date.
  @wrong_id ["channel_not_found", "user_disabled", "is_archived", "cannot_dm_bot" | @nobody]
  @look_again_seconds 24 * 60 * 60

  @impl true
  def notify({:channel, channel}, message), do: explain(post(channel, message))

  def notify({:user, email}, message) do
    # Someone who has never opened the app has no record, and is just looked up.
    user = Accounts.get_user!(email, not_found_error?: false)

    with {:ok, id} <- slack_id(user, email),
         {:error, code} <- post(id, message) do
      # The next message looks it up again.
      if user && code in @wrong_id, do: remember(user, nil, nil)
      explain({:error, code})
    else
      other -> explain(other)
    end
  end

  defp slack_id(%{slack_user_id: id}, _email) when is_binary(id), do: {:ok, id}

  defp slack_id(user, email) do
    # What they typed about themselves counts, and not also the email they sign in with.
    who = (user && user.slack_contact) || email

    if user && user.slack_checked_at &&
         DateTime.diff(Clock.now(), user.slack_checked_at) < @look_again_seconds,
       do: {:not_on_slack, email},
       else: look_up(user, who, email)
  end

  defp look_up(user, who, email) do
    case ask(who) do
      {:ok, %{id: id}} ->
        if user, do: remember(user, id, Clock.now())
        {:ok, id}

      {:error, :not_found} ->
        if user, do: remember(user, nil, Clock.now())
        {:not_on_slack, email}

      error ->
        error
    end
  end

  # Refused as stale when they saved something else about themselves meanwhile.
  defp remember(user, id, at), do: Accounts.remember_slack(user, user.slack_contact, id, at)

  @impl true
  def find(who) do
    case ask(who) do
      {:busy, _ms, code} -> explain({:error, code})
      {:error, code} when is_binary(code) -> explain({:error, code})
      found_or_not -> found_or_not
    end
  end

  defp ask(who) do
    path =
      if String.contains?(who, "@"),
        do: "users.lookupByEmail?" <> URI.encode_query(email: who),
        else: "users.info?" <> URI.encode_query(user: who)

    case call(:get, path, "", []) do
      # Asked for by ID, someone who has left is still there.
      {:ok, %{"user" => %{"deleted" => true}}} -> {:error, :not_found}
      {:ok, %{"user" => %{"is_bot" => true}}} -> {:error, :not_found}
      {:ok, %{"user" => %{"id" => id} = user}} -> {:ok, %{id: id, name: name(user) || who}}
      {:ok, _other} -> {:error, "an answer without a user"}
      {:error, code} when code in @nobody -> {:error, :not_found}
      error -> error
    end
  end

  defp name(user) do
    Enum.find([user["real_name"], user["profile"]["display_name"]], &(&1 not in [nil, ""]))
  end

  defp post(channel, message) do
    body =
      Map.merge(content(message), %{channel: channel, unfurl_links: false, unfurl_media: false})

    headers = [{"content-type", "application/json; charset=utf-8"}]

    if Message.too_late?(message),
      do: :too_late,
      else:
        with({:ok, _} <- call(:post, "chat.postMessage", Jason.encode!(body), headers), do: :ok)
  end

  defp content(text) when is_binary(text), do: %{text: escape(text)}

  # Nothing in a rich text block is read as markup, so a name can have any characters.
  # Notifications use `text`.
  # https://docs.slack.dev/reference/block-kit/blocks/rich-text-block
  # https://docs.slack.dev/reference/block-kit/blocks/context-block
  defp content(%Message{link: {words, url}} = message) do
    lines =
      [%{type: "text", text: message.title, style: %{bold: true}}] ++
        if(message.text, do: [%{type: "text", text: "\n" <> message.text}], else: []) ++
        [%{type: "text", text: "\n"}, %{type: "link", url: url, text: words}]

    %{
      text: escape(message.title),
      blocks: [
        %{type: "rich_text", elements: [%{type: "rich_text_section", elements: lines}]},
        %{type: "context", elements: [%{type: "plain_text", text: message.small, emoji: false}]}
      ]
    }
  end

  defp call(method, path, body, headers) do
    {client, options} = Application.fetch_env!(:cloud_scheduler, :slack_http_client)
    headers = [{"authorization", "Bearer #{Settings.slack_bot_token()}"} | headers]

    case client.request(method, @api <> path, body, headers, options) do
      {:ok, %{status_code: 200, body: body}} ->
        case Jason.decode(body) do
          {:ok, %{"ok" => true} = reply} -> {:ok, reply}
          {:ok, %{"error" => code}} when code in @busy -> {:busy, 1_000, code}
          {:ok, %{"error" => code}} -> {:error, code}
          _other -> {:error, "HTTP status 200 with an answer that makes no sense"}
        end

      {:ok, %{status_code: 429} = reply} ->
        {:busy, retry_after(reply), "HTTP status 429"}

      {:ok, %{status_code: status}} ->
        {:error, "HTTP status #{status}"}

      {:error, %{__exception__: true} = error} ->
        {:error, Exception.message(error)}

      {:error, reason} ->
        {:error, inspect(reason)}
    end
  end

  defp retry_after(%{headers: headers}) do
    text =
      Enum.find_value(headers, "1", fn {k, v} -> String.downcase(k) == "retry-after" && v end)

    case Integer.parse(text) do
      {seconds, _rest} when seconds >= 0 -> seconds * 1_000
      _other -> 1_000
    end
  end

  defp explain(result) when result in [:ok, :too_late], do: result
  # Everyone can see this with the instance, so it never has what someone typed about
  # themselves.
  defp explain({:not_on_slack, email}), do: {:error, "#{email} isn't on Slack"}

  defp explain({:busy, ms, code}) do
    {:error, error} = explain({:error, code})
    {:busy, ms, error}
  end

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
