# Changelog

The newest version is first. The app shows its version at the bottom of the Settings page.

## 0.33.1 (2 January 2027)

- **Fixed:** someone who subscribed could get no direct message, although the panel said that they
  would. That happened when they had already had one about the same stop, for example while they
  held the lock. Subscribing now always brings a direct message about the coming stop, at once if
  your warning time has passed. It makes no difference whether the instance is silenced.

## 0.33.0 (build 33, 2 January 2027)

- **Subscribe to an instance to get a direct message before it stops**, without locking it. Click
  **Manage**: under **Lock** there is now a row **Subscribe**. Any number of people can subscribe,
  also while someone else has locked the instance or while it is off.
- A subscriber is told at the warning time on their own Account page, by the same rules as whoever
  has locked the instance. If you have done both, you get one message. Starting an instance or
  changing its stop time doesn't subscribe you.
- **Unsubscribe when it stops** is ticked each time you subscribe, like the one for the lock.
  Untick it to hear about every stop.
- The Manage panel now says "direct message" and "channel alert", and no longer names Slack.
- The API has `subscribe`, `unsubscribe` and `unsubscribe-on-stop` for an instance.
- **Changed:** nobody is told twice of the same stop. Until now, someone who locked an instance
  again after someone else had held the lock could be.

## 0.32.0 (build 32, 2 January 2027)

- **A bell with a line through it marks each silenced instance**, beside its name in the list and
  after its type in the panel. Point at it to read "Slack channel alerts are silenced by its tag".
  It can't be clicked, because the tag in AWS decides. Nothing moves when it comes or goes.

## 0.31.0 (build 31, 2 January 2027)

- **The tag that names a Slack channel is now on the Settings page**, under **Slack**. It is one tag
  for all accounts. An account keeps only its **Specific channel** and **Override the default
  channel**.
- The rule stays the same: an instance's tag wins over its account's specific channel, and
  the default channel gets the alert too unless the account overrides it. The
  [Slack guide](docs/slack.md#5-choose-who-gets-the-messages) now has a flow chart of this.
- **When you upgrade:** if the accounts that had a tag all had the same one, it is moved to Settings
  for you. It then counts for your other accounts too. If they had different ones, none is used until
  you choose, so alerts go only to the default channel and the accounts' specific ones. Settings and Provider accounts say which account had which.

## 0.30.0 (build 30, 1 January 2027)

- **A tag in AWS can silence an instance.** Choose the tag's key on the **Settings** page, under
  **Slack**. It is one tag for all accounts. An instance that has it set to `true` or `yes`, or
  another value in `MANAGED_TAG_VALUES`, sends no alerts to any channel, and its page says so. Whoever has locked it still gets their direct
  message.

## 0.29.0 (build 29, 1 January 2027)

- **Once the stop time has passed, no message says that an instance is about to stop.** The time was
  checked before each try, but a try could take some seconds, for example while Slack looked for the
  person. Now it is checked just before the message goes. The same goes for a stop that was moved,
  and for **Stop now**, in those seconds.

## 0.28.0 (build 28, 1 January 2027)

- **Whoever has locked an instance always gets their direct message.** Until now there was none
  about a near stop that they set themselves, or if they locked the instance when its stop was
  near. Now it comes at once if their own warning time has passed. A stop that is moved gets a new
  message.
- If Slack was down until the stop, or the stop was only seconds away, they are told after it.
- **Alerts no longer wait for AWS.** An account whose AWS answered slowly could get its alerts
  late. They now go out by themselves, within a minute of when they are due, and within seconds
  for a stop that is set for soon.
- **One alert that Slack doesn't answer, or makes wait, no longer holds up the others.**
- If many instances stop at once and Slack says that there are too many messages, each alert gets
  a turn as soon as Slack allows it, instead of failing and waiting a minute. Slack takes about one
  a second for each channel, so with more than about 50 at once to one channel the last ones take
  over a minute.
- After a restart, alerts wait for the first look at AWS, for up to 30 seconds. So there is none
  about an instance that was stopped while the scheduler was off.

## 0.27.0 (build 27, 1 January 2027)

- **One default Slack channel for everything.** It is at the top of **Settings**, and gets the
  alerts from every provider account.
- **Each account can have a specific channel as well**, and **Override the default channel**,
  which keeps that account's alerts out of the default one. A box on the page shows who will get
  the alerts, before you save.
- A channel in an instance's tag is told in place of the account's specific channel. If both
  channels are the same one, it gets one message. If one of them fails, only that one is tried
  again, and the instance says which it is.
- You don't need to type the "#" of a channel. If you do, it is left out.
- **Nothing changes when you upgrade.** The "Default Slack channel" that each account had is now
  its specific channel, and the new default channel is empty until you set it.

## 0.26.0 (build 26, 31 December 2026)

- **An open page asks whether the sign-in is still good after exactly `SIGN_IN_CHECK_MINUTES`.**
  In 0.25.0 it already did that after half of that time. The server ends the connection if no
  answer has come 2 minutes later.

## 0.25.0 (build 25, 31 December 2026)

- **An open page loses access when the sign-in has ended.** Until now it kept working for as
  long as it was open, also after oauth2-proxy or the sign-in service would have refused the
  person. The server now ends each connection after `SIGN_IN_CHECK_MINUTES`, 15 by default,
  unless oauth2-proxy has let the page ask again. While the sign-in is good, nothing on the page
  changes. Otherwise the page goes to the sign-in.
- The guide says [how that lines up](docs/install.md#when-someones-sign-in-ends) with
  `cookie_refresh` and `cookie_expire`, and what to do if people have to sign in every hour.
- What the example for oauth2-proxy said about `cookie_expire` was wrong. It counts from the
  last time that the sign-in service said yes.

## 0.24.0 (build 24, 31 December 2026)

- **A Debian package.** `make release` and GitHub now make a `.deb` next to the `.tar.gz`. On the
  server, `sudo apt install ./cloud-scheduler_0.24.0_amd64.deb` installs it or upgrades to it.
  An upgrade backs up the database and goes back by itself if the new version doesn't work, as
  `make upgrade` does. The package also takes over from a `.tar.gz` that was installed before.
- `make deb FROM=<file>` makes a `.deb` out of a `.tar.gz` that you have already.
- `apt remove` keeps the settings, the database and the backups. `apt purge` deletes the
  settings too, and never the database or the backups.
- After a power failure in the middle of an upgrade, the next command that changes something
  looks at what is there. It keeps the new version if that works, and goes back if it doesn't.

## 0.23.0 (build 23, 30 December 2026)

- **`make setup` installs everything that a release or work on the app needs**: system packages,
  Podman, the right Erlang, Elixir and Node.js, the libraries, and the browser for the tests. It
  says what is missing, and asks once first. Nobody has to install mise by hand any more.
- `make release` finds those languages by itself, without a change to your shell.

## 0.22.0 (build 22, 30 December 2026)

- **GitHub can make the releases.** Push a tag such as `v0.22.0`, and it runs every check and
  test, packs the file, installs it on throwaway Debian 12 and 13 machines, and leaves a draft
  release for you to publish. Every change on `master` and each pull request is checked too.
  See [the guide](docs/install.md#1-make-the-release).
- **Newer Elixir and Erlang**, 1.20.5 and 29.2.1. Elixir 1.18.3, which was in the releases
  until now, has known security problems. To work on the app you need the new ones too.
- **`make release` says at the start what is missing**, such as the browser for the tests, with
  the command for each. The guide has those steps now.
- `bin/install-requirements` adds what Podman needs to work without root.

## 0.21.0 (build 21, 30 December 2026)

- **Metrics for Prometheus and Grafana Alloy.** Set `METRICS_PORT`, such as 9568, and they are
  at `/metrics` on that port. Without it there are none. Only the server itself can read them,
  unless `METRICS_LISTEN_IP` says otherwise.
- They are totals for each account and region: instances that are on, off, locked or kept on,
  stops that failed or are late, when AWS was last heard, requests to AWS, events, Slack
  messages, and how fast the app is. No single instance or person is in them.
- Examples of the configuration for Alloy, and of alerts, such as for a stop that failed or an
  account that hasn't been heard for 15 minutes. See
  [the guide](docs/install.md#metrics).

## 0.20.0 (build 20, 30 December 2026)

- **"Show older" on an instance's history and on the changes in Settings**, 50 at a time, as in
  the event log of an account. Nothing that is on the page goes away when something new comes in.
- **History is kept for 30 days.** A run is deleted, with what was done to it, 30 days after it
  ended. One that is still going never is. Settings has a new number for it, **Keep history
  for**, and asks before a lower one deletes anything. After an update from an earlier version,
  runs that ended longer ago are deleted within about a minute. To keep them for longer, set
  `RUN_HISTORY_DAYS` before you start it.
- **A run with many changes is short**: the latest 10, and a button for the earlier ones.

## 0.19.0 (build 19, 29 December 2026)

- **Install it with `make`.** `make release` tests the app and packs it into one file for a
  Debian 12 or 13 server. There, `make install` sets up a service with its own user, and
  `make status`, `logs`, `backup` and more look after it. See
  [the guide](docs/install.md).
- **`make upgrade` goes back by itself** if the new version doesn't work, with the database as
  it was. `make rollback` goes back later, and says first if anything would be lost.
- **`/health`** tells programs on the same machine whether the app works. Nobody else gets it.
- Examples for nginx and oauth2-proxy.

## 0.18.0 (build 18, 29 December 2026)

More security hardening, from a second round of the penetration test.

- **A single bad queue message can no longer stall the scheduler's fast updates.** A message
  with an account or instance id that could never be real used to make the handler fail and
  leave the message on the queue, so it came back for ever and stopped every other event.
  Anyone able to write to the queue could have done this. Such a message is now dropped with
  a warning, and a real problem (a database blip, say) is still left to try again.
- **A second guard on live connections from another site.** The app's gate already refuses a
  WebSocket whose origin is another site; it now also turns on the web framework's own origin
  check, so the protection holds even if that gate is ever changed.
- **The API pages an instance's runs**, at most 100 at a time, so a request can't ask for an
  instance's whole history at once.
- **A limit on the account fields an admin types** (the name, the Slack tag key and the default
  channel), so a mistake or a long paste can't fill the database.

## 0.17.0 (build 17, 29 December 2026)

Security hardening, from a penetration test of build 16.

- **A very long schedule line is now refused.** A cron line must be short, as a real one
  always is. Before, a huge line was accepted and saved, and re-reading it on every tick and
  every list could tie up the scheduler. Any signed-in person could have slowed it for
  everyone. The editor now says the line is too long.
- Updated the `mint` HTTP library to 1.12.2, which fixes a reported way for a slow or hostile
  server to waste the app's time on a reply.

## 0.16.0 (build 16, 29 December 2026)

- **A direct message that never came:** if you locked an instance that was due to stop sooner
  than your own warning time, you got no message. Now you get it when the channel does,
  normally 15 minutes before the stop.
- If the stop is even nearer than that, you still get no message, and the lock now says "It
  stops too soon for Slack to warn you."
- **A stop that is late is no longer silent.** If the scheduler was offline when an instance
  was due to stop, it still stops it as soon as it is back. Now it also tells the channel and
  whoever has locked the instance.

## 0.15.0 (build 15, 29 December 2026)

- **The Slack channel is now always told before a stop.** Whoever has locked the instance also
  gets a direct message. Nobody else does. Before, the app tried people first, and used the
  channel only if that failed.
- **The message is new:** the instance and its stop time in bold, who has locked it, one link,
  and the account and tags in small text. The time is the local time of the instance's AWS
  region.
- **Your details is now Account**, with much less text. It shows whether you are connected to
  Slack, and one button connects you and sends a test.
- **Choose how long before a stop you get your message**, from 5 minutes to 2 hours, on Account.
  Until you do, it is the warning time in Settings, which stays the time for the channel.
- **Accounts is now Provider accounts.** An account without a default Slack channel has a notice
  there.
- **Help.** A small "i" explains the lock, the stop time choices, schedules, cron lines, list
  settings, account fields and your member ID. For the lock and for schedules, a moving picture
  plays when you open it. With reduced motion set on your computer it stays still, and you step
  through it.
- The menu at the top underlines the page that you are on.
- People's names start with a capital, such as "Priya" for `priya@example.com`.
- A field with a mistake in it has a red edge again.

## 0.14.0 (build 14, 29 December 2026)

- **Stop now is red, and at the bottom of the panel next to Save**, with a clear gap between
  them. It still asks first.
- **"Save stop time" is now "Save".** It is grey until you change the stop time, and also if the
  time has passed. The line above it says why.
- **Take time off a stop as well as add to it.** Press the minus button past nothing, and "Add
  hours" becomes "Subtract hours". In the API, `extend` takes minutes below 0.
- **The instances list can be grouped by up to ten things**, with a button to add a group and a
  trash icon to remove one. Saving goes back to Settings.
- **Every other Save button is grey until there is something to save**: on Settings, Instances
  list settings, Your details, accounts and schedules. A line near it says why.
- **Buttons that remove something are now a trash icon**, with the words in a tooltip. They
  still ask first, except for a group, which counts only once you save.
- An older version can't start once a list with more than three groups has been saved. Copy the
  database file first if you may want to go back.

## 0.13.0 (build 13, 29 December 2026)

- **"Unlock when it stops" is a tick box on every lock.** It is ticked to begin with, and then
  the lock ends as soon as the app sees that the instance has stopped, whoever stopped it.
- **Untick it to keep the lock** through every stop, until someone unlocks it. While the
  instance is off, only you or an admin can start it. Its schedules still do.
- **Admins can unlock an instance that someone else has locked**, after a question that names
  them. They can change the tick box too.
- A lock always ends when the instance is terminated, or when its tag takes it off the scheduler.
- **The instance type is next to each name**, in the list and in the panel.
- **The list can be grouped, searched and filtered by AWS region and instance type**, and
  filtered by running or stopped. An admin turns these on under Settings, Instances list,
  where they are apart from your tags.
- While you filter by running or stopped, an instance that starts or stops keeps its row until
  you filter again or open the page again.
- In the API, `lock` and `unlock` now return the instance instead of its run, and
  `unlock-on-stop` is new. `locked_by_email` has moved from the run to the instance.
- Locks that are set now are carried over. An older version can't use the database once this
  one has started, so copy the database file first if you may want to go back.

## 0.12.0 (build 12, 29 December 2026)

- **Admins can choose how the instances list looks for everyone**, on a new page under
  Settings: which tags it is grouped by, how each group is sorted (by name, by running or
  stopped, or by stop time), which tags the search box looks in, and which have a filter.
- The choices are next to a preview of the real list, and nothing counts until it is saved.
- Filters can also find the instances without a tag, such as "No client".
- `web-2` now comes before `web-10`.
- This replaces "Group by these tags" on each account. The update carries over the groups of
  the first account that had changed them, and keeps every filter.
- An older version can't use the database once this one has started. Copy the database file
  first if you may want to go back.

## 0.11.0 (build 11, 29 December 2026)

- **Find a time zone by typing part of its name**, such as "syd" or "new york", for a schedule
  and for the fallback time zone in the settings. Only a time zone from the list can be chosen.
- **Try a test copy as several people.** The new setting `TEST_USERS` lists email addresses
  that you can switch between from a strip at the top of every page, without oauth2-proxy.
  Only people in `API_LOCAL_ADDR_RANGES` can use it. While it is set, nobody can sign in
  through oauth2-proxy, so it can't be left on where people really use the app.

## 0.10.0 (build 10, 29 December 2026)

- **An account's event log also shows what polling finds:** new and terminated instances, and
  managed ones that were started or stopped outside the app. A poll that finds nothing new
  adds no line, and neither does anything the app did itself.
- Each line says whether it came from an event or from polling. Without an event nobody knows
  exactly when it happened, so the line says when the app had last looked.
- The Settings page's "Keep events for" counts for these lines too.

## 0.9.0 (build 9, 29 December 2026)

- **You can lock an instance while it is on**, so that nobody else can stop it, or change its
  stop time or schedules. You are then the first to be warned on Slack before it stops. The
  stop time still counts, and the lock is over when the instance stops.
- The list shows every lock: solid blue with "You" for your own, and outlined with the name for
  someone else's.
- Admins can still change an instance that someone else has locked. They are first told who has.
- **Follow the schedule** is now the last of the four choices, and its **Edit** button opens the
  schedules in a window over the page. They are no longer at the bottom of the panel.
- **A time picker** next to every time: two columns, hour and minute, that scroll by wheel, by
  dragging, or with the arrow keys. You can still type any time.
- The API can lock and unlock, and admins give `override_lock` to change a locked instance.

## 0.8.0 (build 8, 29 December 2026)

- **Every usual word for yes in the tag counts as managed:** `true`, `t`, `yes`, `y`, `on` and
  `1`, in capitals or not. It was only `true` and `yes`. Anything else still means that the app
  leaves the instance alone.
- An instance that is already running with one of the new words gets the default stop time when
  the app first sees it as managed, as if it had just been started. `MANAGED_TAG_VALUES` still
  sets other words.
- **Your details** is a new page for everyone. If you use another email on Slack than the one
  you sign in with, type it there, or your Slack member ID. The app checks it with Slack
  before it saves it, and your warnings then go there.
- A button on that page sends you a test message on Slack.

## 0.7.0 (build 7, 29 December 2026)

- **Each account has an event log.** **Events** on the Accounts page lists what arrived in the
  account's queue: when it happened and arrived, the instance, what the event said, and what
  the app did, with the reason if it ignored one or couldn't handle it. Only the people who
  can open Accounts can see it.
- New events wait behind a button that says how many there are, so nothing moves while you
  read.
- **Settings:** "Keep events for" sets how many days the log goes back, 30 to start with. The
  app asks first if a lower number would delete events.

## 0.6.0 (build 6, 28 December 2026)

- **Accounts no longer wait for each other.** Each one has its own supervised processes for
  polling, for starts and stops, and for its event queues. One that is slow, times out or
  crashes has no effect on the others.
- Adding an account, switching it off or on, or removing it starts or ends its processes,
  without a restart.

## 0.5.0 (build 5, 28 December 2026)

- **Stops and scheduled starts go out on time.** They used to wait for the next look, up to
  a minute later, and the page showed a stop time in the past meanwhile. The page now says
  Stopping or Starting as soon as AWS accepts, also when nobody clicked anything. The app
  then checks every 10 seconds until it has settled.
- "Stop is due" shows if a stop time has passed and the stop hasn't been sent yet.
- **Schedules:** a new schedule starts out in the local time zone of the instance's AWS
  region, and the editor says why. You can choose another. Saved schedules keep theirs.
- **Settings:** the time zone there is now the fallback, for a region the app doesn't know,
  and the page says so.
- **Accounts:** an account can be switched off and on again, or removed. The app asks first and
  names the instances that nothing will stop any more. Schedules and history are kept, and
  they come back if the same account number is added again.

## 0.4.0 (build 4, 28 December 2026)

- **Event queues:** each account can have an SQS queue name on the Accounts page. The app
  works out the queue's ARN in every region from that and reads it with the account's own
  role, without a restart.
- **An account is checked with AWS before it is saved.** If the role can't read a
  region, or no region has the queue, nothing is saved, and the form says what to fix. A
  broken account can still be renamed.
- A queue that can't be read or emptied shows an error for that region. Polling carries on.
- A central queue is now set by its ARN. `EVENT_QUEUE_ARNS` replaces `EVENT_QUEUE_URLS`,
  which no longer does anything.
- **Accounts:** Check and Edit are a matching pair of buttons with a proper gap, and the
  account form has larger labels.
- **Error messages** say what is wrong and what to do, such as "Can't reach AWS, state is out of
  date, contact support".
- A tab left open during an upgrade reloads itself, so it no longer keeps the old styling.
- This changelog, and the version on the Settings page.

## 0.3.0 (build 3, 28 December 2026)

- **Accounts:** Check on each account and Check all at the top get new credentials and poll
  every region at once, then say how it went.
- **Instances:** a warning symbol on each instance whose account or region can't be read.
- **Keep on:** adding time to an instance that is kept on asks first, and says that the time
  counts from now.
- **Settings:** a new page, only for people who can open Accounts, for the polling times, the
  default run, the warning time, retries and the time zone. They are kept in the database and
  count at once, and the page shows who changed what.

## 0.2.0 (build 2, 28 December 2026)

- Times are typed and shown on a 24-hour clock.
- After an action, the panel says what happened, in place of the choices. It no longer jumps
  back to the first one.
- An instance shows Starting or Stopping as soon as AWS accepts.
- **Accounts:** one Last update for each region, and whether it came from polling or
  EventBridge.
- `MINUTES_FOR_TESTING` offers minutes in place of hours.

## 0.1.0 (build 1, 27 December 2026)

- The first version.
