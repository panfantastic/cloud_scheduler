# Set up Slack

Before an instance stops, the app tells your Slack channels, and whoever has locked the
instance or subscribed to it. This guide makes the Slack app that sends those messages. It takes about ten minutes.

You don't need a webhook. A webhook posts to one channel only, and this app also sends
direct messages. So it uses a **bot token**, a kind of password that starts with `xoxb-`.
The scheduler only sends to Slack. Slack never needs to reach the scheduler.

The names of pages and buttons come from Slack's documentation on 27 December 2026. If
yours look different, the links still open the right page.

## 1. Make the Slack app

1. In your browser, sign in to the Slack workspace that should get the warnings.
2. Open [this link, which has the settings filled in](https://api.slack.com/apps?new_app=1&manifest_yaml=display_information%3A%0A%20%20name%3A%20Instance%20scheduler%0A%20%20description%3A%20Warns%20people%20before%20their%20instances%20stop%0Afeatures%3A%0A%20%20app_home%3A%0A%20%20%20%20home_tab_enabled%3A%20false%0A%20%20%20%20messages_tab_enabled%3A%20true%0A%20%20%20%20messages_tab_read_only_enabled%3A%20true%0A%20%20bot_user%3A%0A%20%20%20%20display_name%3A%20Instance%20scheduler%0A%20%20%20%20always_online%3A%20false%0Aoauth_config%3A%0A%20%20scopes%3A%0A%20%20%20%20bot%3A%0A%20%20%20%20%20%20-%20chat%3Awrite%0A%20%20%20%20%20%20-%20chat%3Awrite.public%0A%20%20%20%20%20%20-%20users%3Aread%0A%20%20%20%20%20%20-%20users%3Aread.email%0Asettings%3A%0A%20%20org_deploy_enabled%3A%20false%0A%20%20socket_mode_enabled%3A%20false%0A%20%20token_rotation_enabled%3A%20false%0A).
3. Choose your workspace, then click **Next**.
4. Check the summary. It should list four bot scopes: `chat:write`, `chat:write.public`,
   `users:read` and `users:read.email`. Then click **Create**.

If the link doesn't fill in the settings, open <https://api.slack.com/apps?new_app=1>,
choose to create the app from a manifest, and paste in everything from
[`slack-manifest.yaml`](slack-manifest.yaml). Then go on from step 3.

What the scopes allow:

| Scope | Lets the app |
|---|---|
| `chat:write` | Send messages |
| `chat:write.public` | Send to public channels without being added to them |
| `users:read` and `users:read.email` | Find someone on Slack by their email address or member ID. Slack only gives these two together |

It can't read any messages.

## 2. Install it and copy the token

To find the app again at any time, open <https://api.slack.com/apps> and click
**Instance scheduler**.

1. In the left sidebar, click **OAuth & Permissions**.
2. Under **OAuth Tokens**, click **Install to Workspace**. The button may show your
   workspace's name instead.
3. Click **Allow**.
4. You come back to **OAuth & Permissions**. Under **OAuth Tokens**, copy the token
   that starts with `xoxb-`.

If Slack asks for approval instead of showing **Allow**, your workspace only lets
approved apps in. Send the request, and a workspace owner has to accept it before you
go on.

Anyone with the token can post as this app. Don't put it in the repository, in a chat or
in a ticket.

## 3. Check it, before the scheduler uses it

Do this in a terminal on any computer that has `curl`. First store the token. Paste it
when the cursor waits, and press Enter. It isn't shown or kept in your history.

```
read -rs SLACK_BOT_TOKEN
```

**Is the token right?**

```
curl -s https://slack.com/api/auth.test -H "Authorization: Bearer $SLACK_BOT_TOKEN"
```

The answer should start with `{"ok":true` and name your workspace.

**Can it post to a channel?** Use the name of a public channel in place of `your-channel`.

```
curl -s https://slack.com/api/chat.postMessage \
  -H "Authorization: Bearer $SLACK_BOT_TOKEN" \
  --data-urlencode "channel=your-channel" \
  --data-urlencode "text=Test from the instance scheduler"
```

The message should appear in the channel.

**Can it find you?** Use the email address that you sign in to the scheduler with.

```
curl -s -G https://slack.com/api/users.lookupByEmail \
  -H "Authorization: Bearer $SLACK_BOT_TOKEN" \
  --data-urlencode "email=you@example.com"
```

The answer has `"id":"U...` near the start. That is your Slack ID.

**Can it send you a direct message?** Run the channel command again with that ID in place
of `your-channel`. In Slack, the message is under **Apps**, in **Instance scheduler**. Slack's documentation
also says that it can arrive in your messages from Slackbot, so look there too.

If an answer starts with `{"ok":false`, look up its `error` in [the table below](#if-something-goes-wrong).

## 4. Give the token to the scheduler

Set it where the scheduler's other settings are, and restart the scheduler:

```
SLACK_BOT_TOKEN=xoxb-...
```

With the setup in the [live-check guide](live-check.md), that is the file
`/etc/cloud_scheduler.env`. Without a token the scheduler sends no warnings.

The development version (`mix phx.server`) never sends anything to Slack, even with a
token. It writes its warnings to its log.

## 5. Choose who gets the messages

**Your channels are always told**, 15 minutes before each stop. There are at most two for
each instance: the default channel, and one that is picked for the instance. The more specific
choice always wins.

```mermaid
flowchart TD
  A([A channel alert is due]) --> B{"Is the instance silenced?<br/>Silence tag, named in Settings"}
  B -- Yes --> N[No channel gets it]
  B -- No --> C{"Does the instance have a channel tag?<br/>Channel tag, named in Settings"}
  C -- Yes --> T[Pick the tag's channel]
  C -- No --> D{"Does its account have a specific channel?"}
  D -- Yes --> S[Pick the account's channel]
  D -- "No, so nothing is picked" --> O{"Is Override on for the account?"}
  T --> O
  S --> O
  O -- No --> P["Default channel + picked channel<br/>Sent once if they're the same"]
  O -- Yes --> Q["Picked channel only<br/>If nothing was picked, no channel gets it"]
```

One thing isn't in the chart: if the tag's channel can't be reached, the account's specific
channel is told after all. Direct messages to whoever has locked an instance or subscribed
to it are separate, and always go out.

On the **Settings** page, under **Slack**, you set what counts for every provider account:

- **Default channel** gets the alerts from every account.
- **Tag that names a Slack channel** is the *key* of an EC2 tag, such as `slack_channel`. Then
  add that tag to an instance in AWS, with a channel as its value, such as `web-team`. That
  channel is told in place of the account's specific channel.
- **Tag that silences an instance** is below.

On the **Provider accounts** page, click **Edit** next to an account to set what counts for that
one only:

- **Specific channel** is a channel, such as `ops`. It is optional.
- **Override the default channel** is off at first. While it is on, the default channel gets no
  alerts from this account.

For an instance without a tag that names a channel:

| Specific channel | Override | Who gets the alert |
|---|---|---|
| Empty | Off | The default channel |
| Set | Off | The default channel and the specific channel |
| Set | On | The specific channel |
| Empty | On | No channel |

The page shows this for what you have chosen, before you save. If both are the same channel,
it gets one message. Write it in the same way in both, because a name and an ID of one channel
count as two. You don't need to type the `#` of a channel's name.

**To silence an instance**, choose a tag for that, such as `scheduler_silent`, and type its key on
the **Settings** page under **Tag that silences an instance**. It counts for every provider
account. Then add that tag to the instance in AWS, with the value `true` or `yes`, or another that
`MANAGED_TAG_VALUES` has. Its alerts go
to no channel once the scheduler has read the tag. That can take up to an hour, so click **Check**
on the account under **Provider accounts** to have it at once.
Take the tag away, or set it to `false`, to hear about it again. In the scheduler, a bell with a
line through it marks each silenced instance.

**Whoever has locked the instance, or subscribed to it, also gets a direct message**, also if it is
silenced. Nobody else does, and that includes whoever started it. In the scheduler, click
**Manage** next to an instance:

- **Subscribe** gets you a direct message before it stops. Anyone can still change it.
- **Lock** does the same, and keeps everyone but you and the admins from changing it.

Both end when the instance stops, unless you untick that. If you subscribe when the stop is near,
the message comes at once, even if you had one about that stop before.

On the **Account** page people can:

- See whether Slack knows them by the email they sign in with. If it doesn't, they type
  their other email, or their Slack member ID, and click **Connect and send a test**.
- Choose how long before a stop they get their message.

Someone who connects straight from an admin network has no email, so they get none and can't subscribe.

Set a default channel, so that there is always somewhere to send a message. The **Provider
accounts** page says which accounts have nowhere to send theirs.

**Private channels** need two more things:

1. In the channel, send `/invite @Instance scheduler` and choose the app.
2. Use the channel's ID instead of its name. To find it, right-click the channel in
   Slack, choose **Copy**, then **Copy link**. The ID is the last part of the link and
   starts with `C`. It also survives a renamed channel, so it is a good choice for public
   ones too.

## 6. See a real warning

The scheduler only sends warnings when `POWER_ACTIONS=live`. In a dry run nothing will
stop, so it only writes "Dry run: would warn" to its log. The
[live-check guide](live-check.md) goes through a real warning on a throwaway instance.

The channels are told at once about a stop that is set for less than 15 minutes ahead. Whoever
has locked the instance or subscribed to it is told at the time that they chose, or at once if that has passed. So
they also get a message about a stop that they set themselves. If a stop is moved, everyone is
told about the new one.

Alerts go out within a minute of when they are due, if Slack works. If more than about 50 go to
one channel at the same time, the last ones take longer, because Slack takes about one a second.

**Stop now** sends no message, and nor does a start or a stop that fails. The scheduler shows a
failure with the instance.

Once the stop time has passed, no message says that the instance is about to stop. If someone
who has locked an instance or subscribed to it couldn't be told before it stopped, they are told
after it, for up to an hour.

If the scheduler was off when an instance should have stopped, it stops the instance as soon
as it is back. Then it tells the channels, and whoever has locked the instance or
subscribed to it, that it is late.

## If something goes wrong

When a message couldn't be sent, the scheduler shows which one and why with the
instance until it stops. It tries again every minute until then, and for an hour after it
if the stop was late or someone who had locked the instance or subscribed to it wasn't told yet.
Only you see what went wrong with a message for your own subscription.
The log has it too.

| Slack's error | What to do |
|---|---|
| `invalid_auth`, `not_authed` or `token_revoked` | Copy the token again, as in part 2 |
| `missing_scope` | Under **OAuth & Permissions**, scroll to **Scopes** and compare with part 1. After adding one, click **Reinstall to Workspace** at the top |
| `channel_not_found` | Check the spelling. For a private channel, see part 5 |
| `not_in_channel` | Invite the app to the channel, as in part 5 |
| `is_archived` | The channel is archived. Choose another |
| `HTTP status 429` or `ratelimited` | Slack got too many messages at once. It takes about one a second for each channel. There is nothing to do, because the scheduler waits and tries again. If it happens often, give busy accounts a specific channel and turn on **Override the default channel** there |
| `users_not_found` or `user_not_found` | Nobody in this workspace has that email or member ID. The scheduler shows with the instance that their email "wasn't found", and looks again after a day. They can type another on the **Account** page |

## Slack's own pages

- [App manifests](https://docs.slack.dev/app-manifests)
- [Installing an app and its token](https://docs.slack.dev/app-management/quickstart-app-settings)
- [App approval](https://slack.com/help/articles/222386767-Manage-app-approval-for-your-workspace)
- [Sending a message, with all its errors](https://docs.slack.dev/reference/methods/chat.postMessage)
