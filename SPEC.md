# Instance start/stop scheduler: specification

Draft 15, 27 December 2026. Built step by step (section 11). Everything is built except the live check on real AWS and Slack.

**[P]** marks a proposal that the project's owner hasn't confirmed. The owner decided the rest. Build proposals as written unless the owner changes them. Section 12 lists what is still open.

## 1. Purpose

A small web app that starts and stops cloud instances, EC2 first, so that they don't run (and cost money) when nobody needs them. Instances start on a recurring schedule or on demand. Each start gets a stop time, 3 hours later by default. Before a stop, Slack tells the instance's channel, and whoever has locked the instance or is subscribed to it. They can extend the run or keep it on indefinitely.

The instances are spread over several AWS accounts. The app runs on one instance and assumes a role in each account to see and control what is there (section 5, "AWS accounts and access").

**Not in v1:** clouds other than AWS, DynamoDB, roles or permissions beyond the list of people who can see accounts, and running more than one copy of the app. **[P]** Also not in v1: writing EC2 tags, buttons inside Slack messages, and starting or stopping a whole group at once.

## 2. Decisions

| Subject | Decision |
|---|---|
| Database | Local SQLite or Postgres. DynamoDB is optional and out of v1. **[P]** Use SQLite (section 9). |
| Sign-in | The app sits behind oauth2-proxy and reads the user's email from a request header. It has no login of its own. People in chosen networks can also connect straight to the app, as admins. See section 7. |
| Permissions | Every signed-in user can do everything, including editing recurring schedules, except with accounts. Only the email addresses in a server setting can view or edit those. |
| What is managed | Tags on the EC2 instances decide. An AWS IAM policy allows start and stop only on instances that have the tag. The app decides whether its value means managed. |
| Grouping | By configurable tags: `environment` first (`dev`, `infra`, `prod`), then `client` within it. |
| Extending | To any future time, or indefinitely (shown as ∞). There is no upper limit. |
| Started outside the app | The instance gets the default run length, 3 hours. |
| Source of truth | AWS always wins over what the app believes. |
| AWS accounts | Several. The app's own instance assumes a role in each one. |
| Hearing about changes | EventBridge events through SQS. The app polls an account only after hearing nothing for a while. |
| Failed starts and stops | Back off between tries, give up after 15 minutes, and show an error symbol in the app. |
| Managing an instance | One Manage button per row, a fixed side panel that includes the cron details, and the layout "Everything in view" (section 8). Adding time and stopping each take two deliberate steps, because of accidental clicks. |
| Kinds of schedule | Two, which share how long the instance stays on: one starts once at a future time, and one repeats at cron times. |
| Definition of done | Section 11. |

## 3. Which instances the app may touch

**`managed`** says whether the app may start or stop an instance. It is worked out from an EC2 tag whenever the app reads the instance from AWS, and it can't be changed in the app. The app alone judges the value. The tag key and its accepted values are configuration variables:

- `MANAGED_TAG_KEY` defaults to `InstanceScheduler`. AWS tag keys are case-sensitive, so it must match exactly.
- `MANAGED_TAG_VALUES` defaults to every usual word for yes: `true`, `t`, `yes`, `y`, `on` and `1`, in any mix of upper and lower case. Any other value, such as `false`, an empty one or a word the app doesn't know, means not managed, and so does no tag.

There is no separate "scheduled" flag. The app already knows an instance's schedules and shows them. Being on a schedule limits nothing: the instance can still be started, extended and stopped by hand at any time.

Rules:

1. An instance that isn't managed never gets the 3-hour stop and is never started or stopped. **[P]** The instance list hides it unless the user turns on "Show unmanaged". Setting the tag to `false` therefore takes an instance off the scheduler and hides it.
2. **[P]** If the tag is removed or set to `false` during a run, the run ends with reason `unmanaged` and the instance is left as it is. Its schedules stay but don't fire.
3. Some tagged instances still can't be controlled. They appear greyed out with no controls and no explanation, and the API refuses to act on them. **[P]** They are:
   - instances with an instance store root volume, which [AWS can't stop](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/Stop_Start.html)
   - members of an Auto Scaling group (tag `aws:autoscaling:groupName`), because the group may replace a stopped instance
   - Spot Instances
4. The IAM policy checks only that the tag exists, not its value. So AWS blocks starts and stops on untagged instances, but **not** on one tagged `false`. Only the app's own check protects that one, so **[P]** the app reads the instance from AWS and checks the tag again just before sending any start or stop.

## 4. Data model

All times are stored in UTC. Ash resources, grouped by domain.

### Inventory

**CloudAccount**

| Field | Notes |
|---|---|
| `name`, `provider` | `provider` is `aws` in v1 |
| `status` | `on`, `off` or `removed`. See "Switching an account off" in section 5 |
| `account_ref` | AWS account number |
| `role_arn` | Required. The role the app assumes in that account |
| `sts_external_id` | Optional, for roles that ask for one |
| `regions` | List |
| `event_queue_name` | Optional. The name of the account's SQS queue, the same in each of its regions. Empty means polling only |
| `specific_slack_channel` | Optional. A channel for the alerts of this account, as well as the default channel in the settings |
| `override_default_channel` | Off at first. While it is on, the default channel gets no alerts from this account |
| `last_event_at`, `last_polled_at`, `last_error` | **[P]** Recorded per region. The first two decide when to poll |
| `last_read_at` | **[P]** Recorded per region. The last poll that worked, so that the event log knows what is new |
| `queue_error` | **[P]** Recorded per region. Why its event queue can't be read, which is not the same as `last_error`: polling still works |

**EventRecord [P]** (one message from a queue, or one difference that the app found by itself, in the log of the account it belongs to)

| Field | Notes |
|---|---|
| `message_id` | From SQS, or made up for a difference. Unique per account, so a message that is delivered again stays one record |
| `source` | `event`, `poll`, or `app` when the app looked at the instance before or after a start or stop |
| `kind`, `region`, `instance_id`, `detail` | `state_change`, `tag_change` or `other` for a message, and `found`, `terminated`, `started` or `stopped` for a difference. The detail is the state, the keys of the changed tags, or what else it was |
| `happened_at`, `received_at` | When the event says it happened, and when the app first got it or saw it |
| `not_before` | For a difference, when the app had last looked |
| `deliveries`, `last_received_at` | How often it has come, and when it last did |
| `outcome`, `note` | `read`, `ignored` or `failed`, and why |

**Instance**

| Field | Notes |
|---|---|
| `external_id`, `region`, `name` | EC2 instance ID. Unique per account. `name` comes from the `Name` tag |
| `observed_state`, `last_seen_at` | The EC2 state when last read, plus `gone` when AWS no longer returns it |
| `instance_type` | Such as `t3.micro`, copied from AWS. Empty until the instance has been read once |
| `tags` | Map, copied from AWS |
| `managed`, `controllable` | Worked out each time the instance is read. `controllable` is false for the kinds in section 3, rule 3 |
| `power_error`, `power_error_at` | Set when a start or stop is given up on. Shown as the error symbol |
| `locked_by` | User who has locked the instance, or empty |
| `unlock_on_stop` | Whether that lock ends when the instance stops. True for every new lock |

**Subscription** (someone who wants a direct message before an instance stops)

| Field | Notes |
|---|---|
| `instance_id`, `user_id` | At most one for each user and instance. Everyone only sees their own |
| `end_on_stop` | Whether it ends when the instance stops. True for every new one |

### Scheduling

**[P]** A schedule is the rule, and a run is one period of being on. They are separate, so that one day never overwrites another.

**Schedule** (a rule that repeats, or one start in the future)

| Field | Notes |
|---|---|
| `instance_id` | An instance can have several schedules |
| `cron` | Five-field cron, for a repeating schedule only |
| `start_at` | When it starts, for a schedule that starts once only. Each schedule has either this or `cron` |
| `timezone` | An IANA zone such as `Europe/London`. The cron line is read in it, and the times are shown in it |
| `run_minutes` | Above 0, default 180 |
| `last_fired_for` | The scheduled time last handled, so that no occurrence fires twice |
| `last_edited_by` | User |

**Run** (one period of being on)

| Field | Notes |
|---|---|
| `instance_id`, `schedule_id` | `schedule_id` only when a schedule started it |
| `origin` | `cron` (a schedule of either kind), `one_off` (a user in the app) or `external` (started outside the app) |
| `status` | `starting`, `running`, `stopping`, `stop_failed`, `ended`, `failed` |
| `started_at` | When the start was due, requested or first seen |
| `stop_mode`, `stop_at` | `at` with a time, or `indefinite` with no time. A missing `stop_at` alone never means indefinite |
| `last_touched_by` | User who last started or extended it. Empty for `cron` and `external` until someone does |
| `timezone` | The schedule's, kept because the schedule can be gone before the run is over |
| `warned_at`, `warn_error` | When the last of its channels was told about the stop, or why one couldn't be. Cleared whenever the stop time changes |
| `told_channels` | **[P]** The channels that have been told so far, so that none is told twice while another is tried again. Cleared in the same way |
| `came_on_at` | When its start was confirmed. A stop can't begin before that |
| `late_stop_at` | When a stop began that was late, or that someone was still to get a direct message about |
| `ended_at`, `end_reason` | `scheduled_stop`, `user_stop`, `external_stop`, `unmanaged`, `gone`, `start_failed`, `account_off`, `dry_run` |

An instance has **at most one open run** (`starting`, `running`, `stopping` or `stop_failed`), enforced by a partial unique index. Runs that are over are kept as history, and deleted with their power actions `RUN_HISTORY_DAYS` after they ended. A run that is still open is never deleted.

**PersonalAlert** (what became of one person's direct message about a run's stop)

| Field | Notes |
|---|---|
| `run_id`, `user_id` | At most one for each person and run. Deleted whenever the stop time changes, and with the run |
| `told_at`, `error` | When they had it, or why it didn't arrive |
| `late_as` | For someone who was still to be told when the stop began: whether they held the lock (`holder`) or were a `subscriber` |

### Operations

**PowerAction** (work to do, and the audit trail)

| Field | Notes |
|---|---|
| `run_id`, `action` | `start`, `stop` or `adjust` |
| `requested_by` | User, or empty with `source` = `cron`, `reconciler` |
| `old_stop_at`, `new_stop_at`, `new_stop_mode` | For `adjust`. **[P]** The mode can say "indefinitely", which a number of minutes can't |
| `status`, `attempts`, `next_attempt_at`, `error` | `pending`, `sent`, `done`, `failed`, `dry_run` |

`start` and `stop` are `done` only when AWS reports the new state. `adjust` is done at once.

### Configuration

**SettingChange** (append only): `name`, `old_value`, `value`, `changed_by` (user, or nobody if an update of the app did it), `changed_at`. The latest row for a name is its value, and the rows together are the history, which is never deleted. A name with no row has the value from the environment, or its default. The arrangement of the instances list is one of them, and is never in the environment.

### Accounts

**User [P]** (new): `email` (unique, lower case), `slack_contact` (what they typed on Account, if anything), `slack_user_id`, `slack_checked_at`, `warn_minutes` (how long before a stop they get their message; empty follows the setting), `last_seen_at`. Created the first time an email arrives in the header. `last_touched_by`, `requested_by` and `last_edited_by` point here.

## 5. Behaviour

### AWS accounts and access

The app runs on one EC2 instance, whose own role may assume a role in every account it manages. All AWS calls about instances use the assumed role, never the instance's own.

Each managed account needs:

- **A role** that trusts the app's instance role. It allows `ec2:DescribeInstances`, and `ec2:StartInstances` and `ec2:StopInstances` on instances that have the tag.
- For fast updates, **an SQS queue and EventBridge rules**, in each region used. The rules send these events to the queue in their own region:
  - `EC2 Instance State-change Notification` from `aws.ec2` ([format](https://docs.aws.amazon.com/AWSEC2/latest/UserGuide/monitoring-instance-state-changes.html))
  - **[P]** `Tag Change on Resource` from `aws.tag`, for EC2 instances ([format](https://docs.aws.amazon.com/tag-editor/latest/userguide/tag-monitor.html)), so that a changed `InstanceScheduler` tag is noticed quickly

```
each region of an account
EventBridge rules -> SQS queue -> app, with the account's own role
```

- The queue has the same name in every region of the account, and that name is all the app is told. The account number, the region and the role's partition give the rest of its ARN, such as `arn:aws:sqs:eu-west-1:111111111111:instance-scheduler`.
- The account's role also needs `sqs:ReceiveMessage` and `sqs:DeleteMessage` on it.
- **[P]** An account's queue only speaks for that account. Events about another one are dropped.

**[P] One central queue** is possible instead, or as well, for someone who would rather have one queue than one for each region. Its ARN goes in `EVENT_QUEUE_ARNS`, and the app reads it with its own role, which needs the same two permissions on it. If that queue is in another account, its policy must allow the role too.

```
each account and region            central account, one region
EventBridge rule  -------------> default bus -> rule -> SQS queue -> app
```

- A rule can send straight to an event bus in [another account and region](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-cross-account.html). This works [between all regions except GovCloud and China](https://aws.amazon.com/blogs/compute/expanding-cross-region-event-routing-with-amazon-eventbridge). A rule can't send to an SQS queue in another region, so the bus is what makes one queue enough.
- **Use the central account's default event bus**, which [can accept events from other accounts](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-cross-account.html). Its rule should name the managed accounts, so that it ignores everything else.
- Don't create a bus for this. AWS now calls the older kind "Custom Event Bus - Classic". It had no published end date on 27 December 2026, but AWS [recommends the newer kind](https://aws.amazon.com/blogs/aws/introducing-enhanced-custom-event-buses-in-amazon-eventbridge-for-enterprise-scale-event-driven-applications/) for new work, and the newer kind [can't be a rule's target in another region](https://docs.aws.amazon.com/eventbridge/latest/userguide/eb-cross-region.html).
- The bus's policy accepts events from the managed accounts, and each sending rule has an IAM role that may put events on it.
- **Send in one hop.** EventBridge doesn't pass an event on from a second bus to a third, so accounts mustn't relay through one another.

The app depends only on the queues. If AWS changes how buses work, the AWS setup changes and the app doesn't, and polling covers any gap.

The app's instance role needs permission to call `sts:AssumeRole` on the managed accounts' roles.

**AWS resources are named by their ARN** wherever the app is told about one, such as a role or a central queue. An account's queue is the exception, because its ARN follows from its name.

**[P]** Assumed credentials are temporary, so the app renews them before they expire. If a role can't be assumed, the Provider accounts page shows the error for that account and the others carry on.

### Keeping up with AWS

**Events first.** The app listens to every queue all the time. Adding, changing or removing an account's queue counts without a restart. **[P]** An event is a prompt to look, not the truth: the app reads that instance from AWS and then updates its state, tags and run. Repeated or out-of-order events therefore do no harm. A message is deleted only after it has been handled.

**The event log.** Every message in an account's queue is kept in that account's log, with what the app did about it, also when it was ignored or couldn't be handled. A message in a central queue goes into the log of the account it is about, and into none if the app has no such account or it is off. Records are deleted `EVENT_LOG_DAYS` after the message last came. The log is only for people to read: nothing in the app decides anything from it.

Whatever the app finds without an event goes into the same log, whether by polling or when it checks an instance for a start or stop:

- A new instance, and one that has been terminated, managed or not. **[P]** On the first look at a region everything is new, so that adds nothing.
- A managed instance that was started or stopped outside the app, if it is of a kind that the app can start and stop. What the app did itself isn't logged here.
- A poll that finds no difference adds nothing, and neither does a difference that an event has already shown.

**Polling as the safety net.** If nothing has been heard from an account's region for a quiet period, the app reads all of that region's instances once, and the quiet period starts again.

- The quiet period follows the Nyquist rule: check at least twice within the shortest time that matters. **[P]** That time is the 15-minute warning window, so the quiet period is 7 minutes.
- **[P]** Every region is also polled when the app starts, and at least once an hour, because hearing about one instance doesn't prove that nothing was missed about another.
- **[P]** An account with no queue is kept up to date by quiet-period polling alone. It can therefore be used before EventBridge is ready.
- **[P]** A queue that is missing, or can't be read or emptied, is tried again every 30 seconds. The Provider accounts page says why, for that region. A central queue has no account, so its errors are only in the log. Polling carries on, so its instances have no warning symbol.

If reading a region fails, nothing in it is marked `gone` or `external_stop`.

### The one-minute tick

These steps run every minute, never two of the same step at once. Steps 2 to 4 and 6 also run in between, as soon as a stop, a scheduled start or an alert is due, and every 10 seconds while AWS is still starting or stopping something. They run for each account by itself (see "One branch for each account" below), and polling, starts and stops, and alerts don't wait for each other. They work from the database, and call AWS only when there is something to do:

1. **Poll** regions whose quiet period has passed.
2. **Fire** schedules that are due.
3. **Stop** runs whose time has come.
4. **Send** pending power actions, and check on unconfirmed ones.
5. **Tidy** the event log and the history. This is one step for all accounts together, so that it also reaches those that are off.
6. **Warn** about stops that are near. **[P]** Each alert goes by itself and doesn't hold up the others, and Slack gets at most 30 seconds to answer.

All state lives in the database, so a restart loses nothing.

### One branch for each account

Each account that is on has a supervisor of its own in the app's supervision tree, and all of them run at the same time. Below it are four processes: one polls, one starts and stops, one warns, and one keeps a listener for each of the account's queues.

- An account that is slow, times out or crashes doesn't delay or restart any other. One that keeps crashing is tried again every 5 seconds.
- Adding an account or switching it on starts its branch, and switching it off or removing it ends the branch. Neither needs a restart of the app.
- SQLite has one writer, so accounts take turns there. AWS is therefore never called inside a database transaction.
- **[P]** A central queue belongs to no account, so it has a listener outside the branches. Its messages are handled one after the other, so there a slow account can delay another's events, but never its polls, starts or stops.

### Starting

- A user starts an instance with the default length, another length, a chosen stop time, or ∞.
- `stop_at` counts from when the start was requested or scheduled, not from when AWS finishes.
- Starting an instance that is already on adjusts its open run.
- If the instance is still stopping, the start waits until AWS reports `stopped`. **[P]** Its retries and its 15 minutes (see "Failures") count from then.

### Schedules

- A due schedule creates a run with `stop_at` = scheduled time + `run_minutes`.
- If a run is already open, the schedule doesn't create another. The open run keeps whichever stop is later, and ∞ is later than any time.
- Extending a run changes that day only, never the schedule.
- **[P]** A schedule that starts once follows the same rules, and is removed by itself when its time is over. Its run stays in the history. Its start must be in the future when it is saved.
- To take an instance off its schedule, delete the schedule. An instance with none can still be started by hand.
- **[P]** After downtime, only the latest missed occurrence fires, only if its stop time is still ahead, and it keeps that original stop time.
- **[P]** Occurrences before a schedule was created or edited, or while the instance is unmanaged, are skipped and never made up later.
- **[P]** When clocks go forward, a skipped local time fires at the first valid minute after the gap. When they go back, a repeated local time fires once, the first time.
- **[P]** Cron is read as the system crontab reads it, because these schedules replace one. A day of the month and a weekday together mean either, steps such as `*/2` count from the field's first value, and only five fields are accepted, without extras such as `@daily`.
- **[P]** A start isn't lost to bad timing. If the instance is still stopping, or is thought to be on but can't be read from AWS, the schedule tries again each minute while its stop time is ahead. A start that is already failing gets another 15 minutes.
- **[P]** A run whose stop had failed takes the schedule's stop time, even if its own was later or ∞, because someone or something had already asked for it to end.

### Extending, shortening and stopping

- Any user can set the stop to any future time or to ∞, add hours, go back to the schedule, or stop now. In the app each takes two deliberate steps. Following a link, such as one in Slack, never changes anything by itself.
- **Following the schedule** puts the stop back to the end of the scheduled time that is under way now, the latest if there are several. It is refused when none is.
- A stop time can move earlier as well as later. A time in the past is refused.
- ∞ lasts until someone sets a time, stops the instance, or it is stopped in AWS.
- Stop now ends the open run. The next scheduled occurrence still starts the instance.
- Taking a run from `running` to `stopping` is one conditional update (still `running`, still `at`, `stop_at` passed). An extension saved first therefore always wins. After a stop has been sent, the app says so and offers a new start.

### Locking an instance

Someone with a long job on an instance can lock it, so that nobody else stops it.

- Any user can lock an instance that is on and that nobody has locked. **[P]** Then only they can start or stop it, change its stop time, or add, change or remove its schedules. Everyone else is refused, with the name of who has locked it.
- **Unlock when it stops** is a tick on the lock, and every new lock has it. With it, the lock ends as soon as the app sees that the instance has stopped, whoever stopped it. A stop or start in a dry run counts, and so does a start that fails.
- Without the tick, the lock stays through every stop, inside or outside the app, until someone ends it. **[P]** If the tick is put back while the instance is off, the lock ends the next time that it stops.
- Only the user who set the lock, or an admin, can change the tick or unlock. That works while the instance is off too.
- **Admins can override**, and only they. Those are the people in `ACCOUNT_ADMIN_EMAILS` and on the admin networks (section 7). They are first told who has locked the instance. The lock stays, unless they unlock it.
- **[P]** A lock always ends when the instance is terminated or gone, or when the scheduler no longer manages it, because nobody could unlock it then. It stays while the account is switched off, if it doesn't have the tick.
- **[P]** A lock keeps an instance neither on nor off. The stop time still counts, a schedule can still start it or move the stop later, and changes made in AWS still count.
- Whoever has locked an instance gets a direct message before it stops (section 6), as if they were subscribed.
- The lock stays with its holder whatever an admin changes, unless the admin unlocks it or the change is a stop that ends it.

### Subscribing to an instance

Someone who only wants to know when an instance is about to stop can subscribe to it. Any number of people can.

- A subscriber gets a direct message before each stop (section 6). Nothing else brings one but a lock: **whoever starts an instance or changes its stop time isn't subscribed by that**.
- It keeps nobody else from changing the instance. It works while someone else holds the lock, and while the instance is off.
- **Unsubscribe when it stops** is a tick on the subscription, and every new one has it. With it, the subscription ends as soon as the app sees that the instance has stopped, whoever or whatever stopped it. Without it, it stays until they end it. **[P]** A start that fails, one that was never sent or a start in a dry run doesn't end it, because nothing has stopped, and nor does switching the account off. A stop in a dry run does, as for a lock.
- Someone who holds the lock as well gets one message and not two. When the lock ends, they have the subscription that they had before.
- **[P]** It always ends when the instance is terminated or gone, or when the scheduler no longer manages it.
- Everyone sees and changes only their own. Nobody is told who else is subscribed.
- **[P]** The first time that someone subscribes, the app looks up where their messages go. If they can't be found, or there is no Slack token, they are told to set up direct messages on their Account page first. If the lookup gets no answer, they are subscribed anyway. Someone who connects straight from an admin network can't subscribe, because there is nobody to tell.

### Changes made outside the app

- **Started:** a managed instance is `pending` or `running` with no open run. Create an `external` run with `stop_at` = the event's time + default length. If a poll found it, count from when it was first seen.
- **Stopped:** a `running` run's instance is seen `stopping` or `stopped`. End the run with `external_stop`.
- While a start is unconfirmed, a `stopped` reading doesn't count as an outside stop, because AWS can lag.
- An event normally shows these changes within seconds. Without one, a poll finds them within the quiet period.
- **[P]** Managed instances already on when the app first sees them count as started outside the app. The first live run would therefore stop every tagged running instance after 3 hours, unless someone extends it.

### Switching an account off

An account can be switched off and on again, or removed, by the people who can edit it. **[P]** For an account that is off:

- The app does nothing there: no polling, events, schedules, starts, stops or warnings. Its instances aren't in the list, and a start or stop asked for in any other way is refused.
- Its open runs end at once with `account_off`. The instances themselves are left as they are, so one that is running stays on until someone stops it in AWS.
- Its schedules are kept, and its history for as long as any other. Scheduled times that pass meanwhile count as downtime.
- It is only switched on after AWS has answered for every region, as when it was added. It is polled at once, and what is running there then counts as started outside the app at that moment, even if an older event says when it came on.

Removing an account does the same, and also takes it off the Provider accounts page. Nothing is deleted by that: adding the same account number again brings its schedules back, and the history that isn't too old by then.

### Failures

Failures are part of keeping an instance's state up to date. A start or stop has failed only if AWS doesn't report the new state in time, whether or not the request was accepted.

- After AWS accepts a start or stop, the app waits for the event, and also reads the instance every 10 seconds or so until it has settled. If the state still hasn't changed, it sends the request again and waits longer.
- **[P]** The first wait is 2 minutes, by the same Nyquist rule on an expected change of about 4 minutes. It doubles each time. Counting from the original request, the retries go out after 2, 6 and 14 minutes, and none is sent straight away. A request isn't repeated while AWS reports `pending` or `stopping`.
- **After 15 minutes the app stops trying.** The instance gets an error symbol in the app, with AWS's error message if there was one. **[P]** Role ARNs and account numbers in it are hidden, because everyone can see it (section 7). The server's log has the full message. No Slack message is sent.
- A failed start ends the run as `failed`. A failed stop leaves the run open as `stop_failed`, because the instance is still on.
- **[P]** Nothing more happens by itself until a user tries again, extends the run, or a schedule fires. If AWS reports the wanted state later, the app accepts it and clears the error. Trying again also clears it.

## 6. Slack

- **The channels are always told**, 15 minutes before a stop. **[P]** A stop that is set for sooner is told at once. There are at most two:
  1. **The default channel**, one for the whole app, in the settings. It gets the alerts from every account, unless the account has **Override the default channel** on.
  2. **The account's specific channel**, if it has one. If the instance has the tag that names a channel, that one is told in its place. Its key is in the settings, one for the whole app, and without it there is no such tag. **[P]** If the tag's channel doesn't work, the specific channel is told after all.

  The more specific choice always wins. `docs/slack.md`, part 5, has this as a flow chart.
- **[P]** If both are the same, it is told once. A name and an ID count as different, also when they are of one channel. A channel's name is kept and shown without a "#", and one that is typed in front, or is in a tag, is left out. A channel's ID works too, and is kept as it was typed.
- **A silent instance sends nothing to any channel**, not even about a late stop. It is one that has the tag whose key is in the settings, one for the whole app, with a value that the managed tag also takes for yes. Without the setting there are none. **Whoever has locked a silent instance or is subscribed to it still gets their direct message**, because they want to follow it. The instance's page says so, in the space for notices, unless there is an error to show there or the app has no Slack token. A bell with a line through it marks it in the list and in the panel (section 8). There is no switch for it in the app.
- **Whoever has locked the instance, and each subscriber, also gets a direct message**, and nobody else does. It comes at the time that they chose on **Account** (section 8), or else with the channel's. **If that time has passed and they haven't been told of this stop, they are told at once.** It makes no difference who set the stop, or that they locked the instance or subscribed only then. If there was no time before the stop, or Slack didn't work until then, they are still told after it, for an hour: "Your instance db-1 was due to stop at 18:00 today (London time) and has now stopped".
- **Alerts are on time, so that people can still add time.** Each goes out within a minute of when it is due, and one about a stop that is set for soon within seconds. **[P]** A slow AWS doesn't hold them up. Nor does another alert that has to wait. Slack takes about one message a second for each channel. If it says that there are too many, each alert waits as long as Slack asks and gets a turn, so with more than about 50 to one channel at once the last ones take over a minute. After 25 seconds of that the instance says why. An alert that has waited is looked at afresh, so none goes out about a stop that was moved meanwhile. When the app starts, alerts wait up to 30 seconds for the first poll, which can find that an instance is already off.
- Each stop has one message to each channel and one to each of these people, also if they unlock and lock again. **Subscribing afresh brings another, even about a stop that they were told of before**, as the holder of the lock or as a subscriber, because the page has just promised it. Subscribing while they already are, or while they hold the lock, doesn't. A stop that is moved is another one.
- **From the stop time on, nothing says that an instance is about to stop**, in a channel or a direct message. This is checked just before each message goes, also if it had to wait, had failed before, or the app was off, and so is whether the stop was moved or someone used Stop now. From then on people are only told what has happened, as below and as above for those who get a direct message.
- **Stop now sends no message**, because nobody has time to do anything about it. That is also so when an admin stops an instance that someone else has locked, and when an alert was still to be sent.
- A start or a stop that fails sends no message either. It is shown with the instance.
- **[P]** One that doesn't arrive is tried again each minute until the stop, and doesn't hold up the others. None of those that arrived is sent again. If there is no channel to send to, the app says so.
- **A stop that is late**, because the app was off at its time, is still sent at once. Then the channels are told so, and whoever held the lock or was subscribed when the stop began, whatever they were told before. **[P]** That is for one that begins more than a minute late. It is tried for an hour, and nothing is said while AWS refuses the stop, or about an instance that someone else had stopped meanwhile or that is on again. A stop that had to wait for a slow start isn't late. The first line is "db-1 was due to stop at 18:00 today (London time) and is stopping now", or "and has now stopped". The second is "It is late because the scheduler was offline or busy." The link says "Open db-1".
- **[P]** Find the Slack user by email with [`users.lookupByEmail`](https://docs.slack.dev/reference/methods/users.lookupByEmail) (scope `users:read.email`, which has to come with `users:read`). Keep the ID, and check a miss again after a day.
- Someone whose email on Slack is another one can say so on **Account**. Then that email, or their member ID, is used in place of the one they sign in with. **[P]** A member ID is checked with [`users.info`](https://docs.slack.dev/reference/methods/users.info) (scope `users:read`). Someone who has left Slack, or a bot, counts as not found.
- **[P]** Send with [`chat.postMessage`](https://docs.slack.dev/reference/methods/chat.postMessage) (scope `chat:write`, plus `chat:write.public` for public channels the bot hasn't joined).
- **The message** is up to four short lines, always in this order:
  1. In bold, the instance and when it stops: "db-1 stops at 18:00 today (London time)". The holder's direct message starts "Your instance". This line is also what a notification shows.
  2. Only if it is locked: "Locked by Priya. Only Priya or an admin can add time." The holder's direct message says "You locked it. Only you or an admin can add time." A subscriber's says "You're subscribed.", or the same as the channel if someone else has locked it. The name is made from their email. Someone on an admin network is "an admin".
  3. One link to the instance in the app: "Add time to db-1", or "Open db-1" if it is locked by someone other than the reader. Opening it changes nothing.
  4. In small text, the account and the tags that the list is grouped by: "Main account, prod, acme".
- The time is on a 24-hour clock in the time zone of the instance's AWS region, or in the fallback time zone if the app doesn't know the region. It isn't "in 15 minutes", which is wrong as soon as someone reads it late, nor Slack's own date format, which can show AM and PM. It says "today" or "tomorrow", and for one that is late also "yesterday" or the date.
- A Slack failure is logged. When a channel or the holder couldn't be told, the app shows which and why with the instance until it has stopped. A subscriber sees that about their own message only. It never delays a stop.
- **[P]** In `dry_run` the warning is only logged, because nothing will be stopped. Without `SLACK_BOT_TOKEN` there are no warnings.

## 7. Sign-in and safety

- **[P]** Read the email from `X-Forwarded-Email`, which oauth2-proxy sends by default (`--pass-user-headers`). Make the name configurable, because an nginx `auth_request` setup uses `X-Auth-Request-Email` with `--set-xauthrequest`. [oauth2-proxy options](https://oauth2-proxy.github.io/oauth2-proxy/configuration/overview).
- A request from the proxy with no email gets a 401.
- **Anyone who can reach the app directly can forge the header.** So it counts only on connections from the addresses in `TRUSTED_PROXIES`, which is this machine by default. The app listens on `LISTEN_IP`, `127.0.0.1` by default.
- **An open page loses access when the sign-in ends.** The proxy sees a live connection only when it opens, and no header says when the proxy will look at the session again. So the page asks again every `SIGN_IN_CHECK_MINUTES`, and the server ends each live connection that came through the proxy if that hasn't happened 2 minutes after that time. **[P]** The rules:
  - Only a request that came through the proxy with the same person's email gives a connection more time. Nothing that is sent over the connection itself does.
  - The page asks with such a request, `GET /signed-in`, when exactly those minutes have passed, not sooner, when it comes back into view after longer than that, and when its connection fails. While the sign-in is good, nothing on the page changes and nothing typed is lost.
  - When the proxy refuses it, the page is loaded again, so that the proxy shows its sign-in.
  - A direct admin has no sign-in that can end, so their connection has no limit.
- **Admin networks.** Someone who connects straight from a network in `API_LOCAL_ADDR_RANGES` needs no email and is an admin, accounts included. The list is empty by default. **[P]** The rules:
  - Only the address of the connection counts, never one in a header such as `X-Forwarded-For`.
  - A connection from `TRUSTED_PROXIES` is never an admin because of its network, even if a listed network includes it.
  - A direct request that has a proxy's headers is refused, because it means that a proxy is missing from `TRUSTED_PROXIES`. Otherwise everyone behind that proxy would be an admin.
  - Any other address gets a 403 that names it, before anything else is done.
  - What they do is recorded as `direct-admin@` and their address. The proxy can't sign anyone in with such a name. They get no direct message on Slack. An instance they lock is locked by everyone at that address, and others see "Admin" in the list.
  - Websites that an admin visits must not be able to use that access. So a direct request must name the app by an IP address, a name without dots, or the host in `PUBLIC_URL`, and no request, live connection or change may come from another website. That last rule holds behind the proxy too.
  - The app speaks plain HTTP, so use this only on a network where nobody can listen in. A network can't tell people apart, so everyone in it is an admin.
- **Test users.** `TEST_USERS` lists email addresses that someone on an admin network can act as, so that a test copy can be tried as several people without oauth2-proxy. It is empty by default. **[P]** The rules:
  - It is only a setting in the environment. The app can't turn it on or change it, and doesn't start if it is set without `API_LOCAL_ADDR_RANGES`.
  - **While it is set, nobody can sign in through the proxy.** Every request from `TRUSTED_PROXIES` gets a 403 that says why. So it can't stay on unnoticed where people really use the app. The log warns at every start too.
  - Only a direct connection from an admin network can switch, and only to someone on the list, or back to the direct admin. Those people have full access already, so nobody gains any.
  - The choice is in the browser's signed session, and counts only while the setting names that person. It covers pages, live connections and the API. Two people at once need two browsers, or a private window.
  - A test user is an ordinary user, and an account admin only if `ACCOUNT_ADMIN_EMAILS` has them. What they do is recorded under their address.
  - A strip at the top of every page, except the plain text of an error, says that this is a test copy and who one is acting as, with a button for each person. Switching opens the first page, and moves none of the buttons. A link or another website can't do it.
- Use oauth2-proxy 7.15.2 or later. Earlier versions from 7.5.0 have an [authentication bypass](https://www.rapid7.com/db/vulnerabilities/cve-2026-40575/) when `--reverse-proxy` is combined with skip-auth rules.
- **`GET /health`** says "ok" and the version, or a 503 if the database can't be read. It needs no sign-in, and only answers a connection from the machine that the app runs on, without a proxy's headers. For anyone else it is a page like any other, and doesn't exist.
- **`GET /metrics` [P]** has totals for Prometheus, or for anything that reads its text format, such as Grafana Alloy. The rules:
  - It is off unless `METRICS_PORT` is set. It has an address and port of its own, and nothing else is there. The app's own port doesn't have it.
  - Nobody signs in there, so whoever can reach it can read it. So it listens on `METRICS_LISTEN_IP`, `127.0.0.1` by default.
  - There are only totals: nothing about a single instance, and no people. An account is there by its name and its ID, and its own queue by its ARN.
  - **How things are now** comes from the database at each request, for the accounts that are on: instances by state, how many are locked, kept on, failed to stop or are over a minute late to stop, when each region was last heard, whether it or its queue can't be read, and the app's version, start time, memory, database size and whether it is a dry run.
  - **What happened** is counted since the app started: starts and stops that are over and how late they were, requests to AWS, reads of the queues, events and how late they were, Slack messages, and how long pages, clicks and database queries took. Everything that can be known beforehand is there from the start, at 0, because an alert can't see a first failure otherwise.
  - A time is a Unix time and never "since", so that it goes on growing older when the app hangs.
  - If the database can't be read, the answer is a 503 and not zeros. If the port is taken, the log says so and the app runs without it, because stopping instances matters more.
- In development only, a configured email stands in for the header. The production build must refuse to start with it set.
- **[P]** Power actions start in `dry_run`: the app records what it would have done and changes nothing in AWS. Someone must set `POWER_ACTIONS=live`. A dry-run start or stop ends its run with reason `dry_run`. An instance left on then gets a new `external` run once the app notices it, so the log shows a would-be stop about every 3 hours.
- **Accounts are only for the email addresses in `ACCOUNT_ADMIN_EMAILS`**, compared without regard to case. That covers viewing and editing. If the list is empty, nobody can open them. Changing the list means changing the setting and restarting the app.
- **[P]** Everyone else gets a 403 with an explanation, and doesn't see the link. They still see the names and regions of accounts on the Instances page, because it groups by account and says which regions can't be read, but not why. The API gives nothing about accounts to anyone.
- Tests never call AWS or Slack.

## 8. Screens and API

### Screens [P]

1. **Instances** (home): grouped by tags as described below, with search and the filters that an admin chose. Each row has name, instance type (such as `t3.micro`, in quieter text), state, stop time or ∞, any schedule in plain words (such as "Weekdays, 09:00 to 12:00"), an error symbol after a failed start or stop, a lock if someone has locked it, a solid bell with a line through it beside the name if the instance is silenced (section 6), and one Manage button. The bell can't be clicked, because the tag in AWS decides. It says "Channel alerts are silenced by its tag" under the pointer and to screen readers, its room is kept when it isn't there, and without a Slack token there is none. A lock of one's own is solid blue and says "You". Someone else's is outlined, with their name. That fills a side panel, which is always there. On narrow screens Manage opens the instance's page instead.
2. **Instance:** the same controls as the panel, then tags, and the history of runs and power actions with who did what, newest first. It shows 50 runs, and **Show older runs** adds 50 at a time. A run that comes in on top takes none of the others away. A run with more than 10 power actions shows its latest 10, with a button for the earlier ones. The page says how long the history is kept.
3. **Provider accounts**, only for the people in `ACCOUNT_ADMIN_EMAILS` (section 7): the fields in section 4, and for each region the last update, how it came, and the last error. A queue that can't be read is shown there too, and says that polling carries on. The last update is when the app last heard from AWS either way, and says "EventBridge" or "Polling", or "Polling failed". **Check** on an account gets new credentials for its role and polls all its regions now, and **Check all** does so for every account. Each account shows that it is being checked, and then how that went, in space kept for it. Saving an account is only possible once AWS has answered with the values as typed: every region for a new account or a changed account number, role or external ID, and otherwise only the regions that were added. A new queue name must be readable in at least one region. If someone else has changed the account meanwhile, it isn't saved either. **Save** is lit once something in the form differs from what is stored, or, for a new account, once something is filled in. If the check fails, nothing is saved, the form keeps what was typed, and it says what is wrong and what to do. Nothing else is checked, so a broken account can still be renamed, or have a region or its queue name taken away. An account that is slow or fails doesn't hold up the others, and one that is being checked isn't checked twice at once.

   **Slack** is the last part of the page where an account is edited: **Specific channel**, and **Override the default channel** with the word On or Off beside it. The help under **Specific channel** says that an instance's tag can name another one. A box, "Alerts from Main go to", names the channels that these lead to, before they are saved. It keeps its size. If there is no channel it turns amber, and says so and what to do. That can still be saved, because instances can have a channel of their own.

   An account that is on and whose alerts have no channel to go to says so in a notice, because nobody would be told about an instance there that nobody has locked or subscribed to. It says that an instance's tags can name a channel, in the same words with and without a key for that in the settings, so that nothing moves when it is set. If it has no specific channel but gets the default one, a line in the same place says so, and both take the same room, so nothing moves when the default channel changes. Without a Slack token there is neither.

   **Switch off** and **Remove** (a trash icon) are on the page where an account is edited. Each asks first, and names the instances that nothing will stop any more. An account that is off stays on the page, says so, and has **Switch on** in place of Check. If AWS refuses then, it stays off, and the reason is shown in space kept for it.

   **Events** on an account opens its event log, newest first: when the app noticed each one, whether that was from an event or by polling, when it happened, the instance, what happened, and what the app did. New ones wait behind a button that says how many there are, so no line moves while someone reads. If one that is on the page has only come again, the button says "Update the list". The page says so if the account is off, has no queue, or has one that can't be read.
4. **Settings**, only for the same people as Provider accounts, linked and refused in the same way. There is no API for them.
   - The settings that can be changed here are the default length of a run, the warning time, the quiet and full polling times, the first retry and the give-up time, how many days to keep the event log and the history, the default Slack channel, the keys of the tag that names a Slack channel and of the one that silences an instance, and the fallback time zone, with a line that says when it is used. Until one is changed here, its value comes from the environment. The default channel and those tags can only be set here, and are empty until then. After that, the one saved here counts, also after a restart.
   - Everything else stays in the environment only, because it decides who gets in or which machines can be touched, or is needed before the database opens. That includes `POWER_ACTIONS`, the managed tag, the admins and the networks.
   - **Save settings** is lit only when something has changed and nothing is marked as wrong. Nothing is saved until it is pressed, and then it counts at once, without a restart. Runs and schedules that are already there keep their times. Keeping events or history for fewer days asks first, because older ones are then deleted.
   - Each value has limits, and a mistake is explained next to it, in space kept for it. The quiet time can be at most half the warning time, so that a change made in AWS is noticed before a stop near it. The full polling time can't be shorter than the quiet time, and the give-up time must be longer than the first retry.
   - If someone else changes another setting meanwhile, both changes stay. Below the settings is who changed what, and when: the latest 50, and **Show older changes** adds 50 at a time. The app's version is at the bottom, and `CHANGELOG.md` has what is new in each one.
   - **Slack**, first on the page, has the default channel, **Tag that names a Slack channel** and **Tag that silences an instance**, with a **Save** of their own. **[P]** Until 0.31.0 each account had its own tag for a channel. If those were all the same, the upgrade makes it the setting, and it counts for every account. If they differed it chooses none, and a notice here and on Provider accounts names what each account had, until an admin types one or clicks **Use no tag**. Then the notice goes, but its place stays until the page is opened again.
   - **Instances list**, next, says in words how the list is arranged, and **Edit** opens a page of its own for that. See "Grouping, sorting, search and filters" below. That is the only way there.
5. **Account**, for everyone, and only ever about oneself. There is no API for it.
   - **Slack** says "Connected as Sam", with the name that Slack gives, or "Not connected". The page asks Slack when it opens, so someone whose sign-in email is known there has nothing to do. There is one field, "Slack email or member ID", which starts out with that email.
   - Its one button looks the person up, saves, and sends a test, all in one press and also in a dry run. It says **Connect and send a test**, or, when they are connected and the field is unchanged, **Send a test message**.
   - Under it is one line, in space kept for it: "Test sent. Look for it in Slack.", or what went wrong and what to do. If Slack doesn't know them, the field has a red edge, and nothing is saved, so an earlier connection is kept. If Slack can't be asked, or the app has no token, it says that, and never blames what they typed.
   - **Warning time** is how long before a stop of an instance that they locked or subscribed to they get their message: 5, 10, 15 or 30 minutes, or 1 or 2 hours, with its own **Save**. Until they choose, it is the warning time in the settings. It can be chosen before Slack is connected.
   - Someone who connects straight from an admin network has no email, so they only see "Sign in to set up your account."

**Help.** A small "i" in a circle, straight after what it explains, opens a box over the page. There are few of them, and none on a button that says what it does.

- It opens on a press only, never when the pointer passes over it, and nothing moves. One box is open at a time. **Close**, Escape or a press outside closes it, and the focus goes back to the icon. It also works when the controls beside it are disabled.
- In the side panel the box opens to the left of the panel, so what it explains stays in view. Elsewhere it opens below the icon, or wherever there is room.
- It has a title and two or three short steps. The lock, subscribing and the schedule editor also have an animated picture. It plays once when the box is opened, one step at a time, for about nine seconds, and the button then says **Play again**. The step that it shows is marked, and all of them stay on the screen. It is only a picture, and changes nothing.
- With reduced motion set on the computer, nothing plays. The button says **Show me** and then **Next step**, and each press shows the next still picture.
- They are in the lock's row and the row for subscribing, and beside the heading of the choices, "Follow the schedule", the heading of the schedule editor, its cron line, the groups and the filters in the list's settings, the role ARN and queue name of an account, and the Slack field on Account. The one on the cron line explains its five parts, for someone who has never seen one, with three examples.

**The controls** are the same in the panel and on the instance's page, and always in this order:

- The name with the instance type in quieter text, and after that the bell of a silenced instance. Then the state, and when it stops or next starts. Then a line that says that changes here don't change the schedule. After a failed start or stop, the error is there instead.
- **One box with two rows, Lock and Subscribe**, both always there and each always the same height, so that nothing moves. Each has a symbol, which is solid blue while it is on for this user, a title, a line that says what that means, one button, a tick box and an "i". The "i" is in the corner, because beside the title it would move when the title changes.

  | | Lock | Subscribe |
  |---|---|---|
  | Neither | "Not locked. Anyone can change it." **Lock** | "Not subscribed. You won't get a direct message before it stops." **Subscribe** |
  | Subscribed | The same | "Subscribed. You'll get a direct message before it stops." **Unsubscribe** |
  | Locked by this user | "Locked by you. Only you or an admin can change it." **Unlock** | "Subscribed. Your lock includes the direct message." No button |
  | Locked by someone else | "Locked by Priya. Only Priya or an admin can change it." No button. An admin reads "You can still change it, because you are an admin." and has **Unlock** | Works as always |
  | No direct messages set up | The same | "Set up direct messages on your Account page first." The button is disabled, and the page is linked |

- **The controls never name Slack**, in a text, an error, a tooltip or for a screen reader, because there can be other ways to send messages later. They say "direct message" for one to a person and "channel alert" for one to a channel.
- **The lock** has the tick box **Unlock when it stops**. Lock is disabled while the instance is off, and the tick box while there is no lock. If someone else has locked it, the tick box and everything below are disabled where they are, and there is no Unlock. For an admin they aren't, but saving, stopping or unlocking first asks: "priya@example.com has locked this instance." The tick box doesn't ask, because it is under that person's name and can be put back.
- **Subscribing** takes one press and asks nothing, and the same button ends it. Its tick box is **Unsubscribe when it stops**, disabled unless the user is subscribed and doesn't hold the lock. A change of the tick counts at once.
- Four choices, always all shown:
  1. **Add hours** to the current stop, or counted from now if there is none. The minus button goes on below nothing, and then the words are **Subtract hours**, which are taken off the current stop. With no stop to take them off, it goes no lower than 1. When stopped, **For some hours** from now, starting at the default length. Adding hours to an instance that is kept on asks first: "It is set to keep on. It will now stop today at 23:10, 3 hours from now." Cancel leaves it kept on.
  2. **Until a time:** a day and a time.
  3. **Keep on:** ∞, no stop time.
  4. **Follow the schedule**, with the schedule in words, and when it stops or next starts. The choice is disabled when no scheduled time is under way. Its **Edit** button opens the schedules, always works, and doesn't select the choice. Without a schedule it says **Add a schedule**, and opens the editor straight away.
- A sentence that says what will happen, such as "It will stop today at 13:00." When the main button is off, it says why, such as "No change to save." or "That time has passed. Choose a later time, or use Stop now."
- The main button, below the choices because it comes after choosing: **Save** when on. When stopped it says what it does, such as **Turn on for 3 hours**. Nothing changes until it is pressed. It is grey while there is nothing it could do: when the choice is wrong or not made yet, and, for Save, until it would change the stop time. Following the schedule and keeping on count as a change too. While the instance is stopping, this button is disabled. If the instance goes on or off while someone is choosing, the sentence says so, and nothing is sent until they choose again. Turning an instance on by hand never changes its schedules.
- **Stop now**, in red beside the main button, with a clear gap between the two. On a phone it is below it. It is always there, and disabled while the instance is off. It opens a question over the page, "Stop db-1 now?", with **Stop db-1** and **Cancel**. The question never opens over the Stop now button, so a double click can't answer it. Focus starts on Cancel, Escape cancels, and clicking next to it does nothing.

Opening an instance selects the choice that matches its current stop. Using a control selects its choice.

**After an action is accepted**, whether a start, a new stop time or a stop, everything below the name and state is replaced by what happened, such as "Turning on db-1." and "It will stop today at 13:00." It keeps up with the instance, such as "db-1 is on." It takes the same space, so nothing around it moves.

- It stays until the user presses **Back to the choices** or, in the panel, **Close**, or presses Manage again. Then the choice that matches the new stop is selected.
- In a dry run, a start or stop says that nothing was sent to AWS, and going back shows the choice as the user left it.
- If AWS refuses for now, it says why, and that the app will try again. If the app itself refuses, the choices stay as they are, with the reason below them.
- A second click does nothing.

**The state** is what AWS last reported, with one exception. From when AWS accepts a start until it reports a change, the state is "Starting", and in the same way "Stopping" after a stop, here and in the list. A dry run never shows either. This is so whoever asked: a user, a stop time or a schedule. If a stop time has passed and the stop hasn't been sent yet, the page says "Stop is due" instead of a time in the past.

**When AWS can't be read** for an account or a region, whatever the reason, every instance in it has a warning symbol next to its state in the list, unlike the one for a failed start or stop. The panel has it too, and says "Can't reach AWS, state is out of date, contact support. Last known state: today at 22:05." and the list says so once at the top, for the whole region. Everyone sees this, without the details of the account. It goes away when reading works again.

**Minutes for testing:** with `MINUTES_FOR_TESTING` set to `true`, the first choice is **Add minutes**, **Subtract minutes** or **For some minutes**. It starts at 5 minutes and goes up and down by 1. It is off by default.

**The schedules** open in a modal over the page, which shows one of three things at a time. There is never a second modal on top, and its top edge and width stay the same.

- **All of them**, soonest first: when each runs and its time zone, and the next start and cron line if it repeats. Each has **Edit**, and below are **Add a schedule** and **Close**. If someone else has locked the instance, they can be read and not changed.
- **The editor** for one, as below. Saving or removing goes back to all of them, which says "Added", "Saved" or "Removed".
- **A question** in place of the editor, before a schedule is removed, or before an admin changes one of an instance that someone else has locked. Cancel goes back to the editor with what was typed.

Escape does what Cancel or Close does, and clicking outside does nothing, so nothing typed is lost. Focus goes to the heading, and back to Edit on closing.

**The time picker** opens from the clock button next to every time, over the page, so nothing moves. It has two columns, hour and minute, which each show five values with the chosen one in the middle.

- The columns scroll by mouse wheel, by dragging or swiping, and with the up and down arrow keys. Clicking a value chooses it. They go round, so 00 comes after 23, and neither changes the other or the day.
- Each change goes into the box at once, and into the cron line in the editor. Nothing is saved by it. **Done**, Enter, Escape and clicking elsewhere close it.
- The time can still be typed.

**The schedule editor** shows, always in this order:

- **Once**, with a day and a start time, and **Repeating**, with a button for each weekday, a start time and the cron line. Both are always in view, and using a control selects its kind. A new schedule begins as Once, tomorrow at 09:00.
- The weekdays with the start time and the cron line are two views of the same thing, and changing one updates the other. If the cron line can't be shown as weekdays and one time, those are empty.
- How long it stays on, in steps of 30 minutes, and the time zone. Both kinds use these. A new schedule starts out with the local time zone of the instance's AWS region, or with the fallback time zone from the settings if the app doesn't know that region, and a line says why. The API does the same if it is given no time zone. A schedule that is saved keeps its own.
- **[P]** The time zone is a box with a list. Typing part of a name, such as "syd" or "new york", leaves only the zones with that in their name, with those where a word begins with it first. Clicking one, or the arrow keys and Enter, chooses it. A whole name typed is chosen when leaving the box. Otherwise leaving it puts back the zone before, as Escape always does, and Escape closes the list and not the window. The list lies over the page and keeps its size, so nothing moves. The fallback time zone in the settings has the same box.
- Two lines that say what will happen, such as "It will run weekdays, 09:00 to 12:00." and "Next start: tomorrow at 09:00." Mistakes are explained there, and nothing is saved until they are put right. If someone else changed the schedule meanwhile, that is said there too, and their change stays.
- **Add schedule** or **Save schedule**, **Cancel**, and for a saved one a trash icon, **Remove schedule**, which asks first. The first is lit only when what was chosen can be saved, and for a saved schedule only once it has changed. The instance keeps running if it is on.

**Buttons**, on every page:

- One that saves is lit only when there is something to save, and otherwise a line near it says why it is grey. One that adds something new is lit as soon as it could be added.
- One that removes something is a trash icon. Its words are in a tooltip, and screen readers read them. The last button of a question keeps its words.

**For readers with dyslexia**, on every page:

- **[P]** A tab that is open while the app is upgraded loads its page again, because it would otherwise keep the old styling with the new page.
- Nothing moves. Rows and messages have space kept for them, and live updates don't reorder the list or change a choice someone is making.
- Every error message says what is wrong and what to do about it, and never only that something "may" be so.
- Text is at least 18 pixels, with line height 1.5 and slightly wider spacing, left-aligned, on an off-white background, without italics or all capitals. Contrast is at least 4.5 to 1, except where an instance is greyed out.
- State is always a word as well as a colour. Times are "today at 12:00" and not a full date, where they are near.

Pages update by themselves whenever something changes. Times show in the viewer's time zone. They are always shown and typed on a 24-hour clock, such as 14:30, whatever language the browser uses. When typing, `9:30`, `09.30` and `0930` are understood too. Anything else, such as `2:30 PM`, is explained and never saved as a different time. Unmanaged instances are hidden by default. "Show unmanaged" lists them without actions, with their tag value or "no tag".

### Grouping, sorting, search and filters

One arrangement holds for everyone and every account. By default the list is grouped by `environment`, expected to be `dev`, `infra` or `prod`, and then by `client` within each environment, and sorted by name. Each group has one flat heading, so that columns line up everywhere.

```
dev               build-1, build-2
prod, acme        web-1, web-2
prod, globex      db-1
prod, No client   bastion
```

**Instances list settings** is a page under Settings, only for account admins, with the choices next to a preview:

- **Groups:** up to ten, each a tag, the region or the instance type, from A to Z or Z to A. Choosing one that another row has swaps the two. **Add a group** gives an empty row below the others, which offers what no row has yet and changes nothing until something is chosen. A trash icon on each row removes it, the rows after it move up, and none at all means one list. There is always room for three rows, so that nothing below them moves until there are more.
- **Inside each group:** sorted by name, by running or stopped, or by stop time, either way round.
- **Search and filters:** for each tag, and for the region and the instance type, whether the search box looks in it, and whether it has a menu above the list. Search always looks in the name and ID. By default `client` and `environment` have menus. **Running or stopped** can have a menu too.
- **AWS details** are what AWS says about every instance: region, instance type, and running or stopped. They have a table and a part of each menu of their own, apart from the tags, so that they can't be mistaken for a tag called `region`. Above the list and in the words on the Settings page, such a tag is called "region (tag)".
- **The tags to choose from** are all that any instance has, managed or not, in every account and region that is switched on, as last read from AWS. `Name` is left out. They are from A to Z, with those that AWS adds itself (`aws:`) last. One that is in use here stays, even once no instance has it.
- **The preview** is the real list as these choices would show it, with a search box and filters that work. It changes at once and keeps its size.
- Nothing counts until **Save list settings**. It goes back to Settings, which says that it is saved. **Undo changes** goes back to what is saved. Both are lit only when something has changed, and a line above them says whether it has. Following a link or going back in the browser with unsaved changes asks first, in a modal, and the browser asks before the tab is closed. If someone else saves meanwhile, a page without changes follows, and one with changes keeps them and says so.
- Who changed it is in the list of changes on the Settings page.

**[P]** The details:

- Values come from the tags as they are. An environment other than the three expected still gets its own group.
- Instances without the tag come last in either order, under "No environment" or "No client". If nothing in a group has the next tag, that level is left out, as in `dev` above.
- Tag keys must match AWS exactly, including case. Values that differ only in case, such as `Prod` and `prod`, share a group.
- Sorting ignores case and takes numbers as numbers, so `web-2` comes before `web-10`. Instances that are alike are sorted by name, A to Z. By stop time, those without one come last in either order.
- A row doesn't move while someone looks at it. When an instance starts, stops or gets another stop time, its row stays where it is until the page is opened again, a filter is changed, or an admin saves another arrangement. In the same way no row comes or goes because its instance has started or stopped, while the list is filtered by running or stopped. There, one that is starting or stopping is still running. A lost connection to the app counts as opening the page again.
- With more than one account, the account comes first in the heading, from A to Z.
- A filter offers All, the values in use, and "No client" if an instance lacks the tag. A filter that is switched off no longer counts for anyone who was using it, so nothing is hidden unseen.
- All of this is only for viewing. It never affects what is managed, and schedules are set per instance.
- Accounts used to have their own `group_tag_keys`. The update takes the groups of the first account that had changed them, and gives a filter to every tag that some account was grouped by.

### API [P]

A JSON API at `/api`, built with `ash_json_api` 1.9 from the same Ash actions as the pages, so the two can't behave differently. Access is the same as for the pages (section 7). There is no other way in, and no separate account for scripts.

- **Instances:** list and read, including any schedule, its next start and any error, who has locked it, with a filter on any tag, and `filter[region]` and `filter[instance_type]`. Lock, unlock, and choose whether the lock ends with a stop. Subscribe, unsubscribe, and choose whether that ends with a stop, each only for the user who asks: `subscribed` and `unsubscribe_on_stop` are about them, and nothing says who else is subscribed. `search` looks in names and IDs, and in the tags in `search_tags`. A filter for `(none)` finds the instances without the tag.
- **Runs:** list an instance's runs, start, set stop time (a time or `indefinite`), extend (by less than 0 minutes to take time off), follow the schedule, stop now. An admin who changes an instance that someone else has locked, its lock or its schedules, gives `override_lock`.
- **Schedules:** list, create, edit, delete. Give either `cron` or `start_at`. Giving a saved schedule the other one changes its kind.
- **Errors:** a refused action returns a 4xx status with a message a person can act on.

Accounts are viewed and edited only in the app, by the people allowed to (section 7).

## 9. Technology

The app uses Ash (Elixir) domains, with the provider and notifier as plain behaviours outside Ash. The rest is proposed. Versions are the latest on hex.pm on 27 December 2026.

| Part | Choice |
|---|---|
| Framework | Ash 3.43, **[P]** Phoenix 1.8 and LiveView 1.2 |
| Database | **[P]** SQLite through `ash_sqlite` 0.3 |
| AWS | **[P]** `aws` 1.0 (aws-elixir) for EC2, STS and SQS, with `aws_credentials` 1.1 for the instance's own role |
| Cron parsing | **[P]** `crontab` 1.2, with time zones from `tz` 0.28 |
| Background work | A supervisor for each account, with processes for polling, for starts and stops, and for its queues. No job queue |

- **Why SQLite:** one copy of the app, a trickle of writes and a few users don't need a database server. The cost is that `ash_sqlite` is before 1.0 and has no row locks, which this design doesn't need.
- **SQLite settings:** turn on write transactions, use `pool_size: 1` for the writing repo, and keep `busy_timeout` above `timeout`. [ash_sqlite guidance](https://ash-sqlite.hexdocs.pm/transactions.md).
- **One database, not both:** the data layer is set on each resource, so supporting both means maintaining two sets of migrations. Keep database-specific SQL out of the resources so that moving to Postgres stays cheap.
- **Why no job queue:** PowerAction rows already are one. `ash_oban` also requires the Postgres driver and is tested only against Postgres.
- **Elixir:** Ash needs 1.17 or later. Record the exact Elixir and Erlang versions in `.tool-versions` in the first commit.

**Provider** behaviour: `list_instances(account, region)`, `get_instance(instance)`, `start(instance)`, `stop(instance)`. A separate **EventSource** behaviour delivers events, with `SQSEventSource` first. `EC2Provider` is the first, and another cloud is a new module.
**Notifier** behaviour: `notify(target, message)`. `SlackNotifier` is the first.
Tests use a fake of each (section 11).

## 10. Configuration [P]

Those marked * are only where a setting starts from. Once it is saved on the Settings page, that value counts.

| Setting | Default |
|---|---|
| `MANAGED_TAG_KEY` | `InstanceScheduler` |
| `MANAGED_TAG_VALUES` | `true,t,yes,y,on,1` |
| `DEFAULT_RUN_MINUTES` * | 180 |
| `WARN_MINUTES` * | 15 |
| `EVENT_QUEUE_ARNS` | None. Only for a central queue. An account's own queue is set with the account |
| `QUIET_POLL_MINUTES` * | 7 |
| `FULL_POLL_MINUTES` * | 60 |
| `ACTION_FIRST_WAIT_MINUTES` * | 2 |
| `ACTION_GIVE_UP_MINUTES` * | 15 |
| `EVENT_LOG_DAYS` * | 30, from 1 to 366 |
| `RUN_HISTORY_DAYS` * | 30, from 1 to 366 |
| `POWER_ACTIONS` | `dry_run` |
| `ACCOUNT_ADMIN_EMAILS` | None, so nobody can open the accounts. Email addresses with commas between |
| `AUTH_EMAIL_HEADER` | `x-forwarded-email` |
| `LISTEN_IP` | `127.0.0.1`. `0.0.0.0` means every IPv4 address, and `::` every address |
| `TRUSTED_PROXIES` | `127.0.0.1,::1`. Addresses or CIDRs whose email header counts |
| `SIGN_IN_CHECK_MINUTES` | 15, from 1 to 1440. How often an open page asks whether the sign-in is still good |
| `METRICS_PORT` | None, so there are no metrics |
| `METRICS_LISTEN_IP` | `127.0.0.1`. The address for the metrics, written as for `LISTEN_IP` |
| `API_LOCAL_ADDR_RANGES` | None. Networks whose direct connections are admins |
| `TEST_USERS` | None. Only for a test copy. Email addresses that direct admins can act as. While it is set, nobody can sign in through the proxy |
| `DEFAULT_TIMEZONE` * | `Europe/London` |
| `MINUTES_FOR_TESTING` | `false`. `true` offers minutes in place of hours in the Manage panel |
| `DATABASE_PATH`, `SLACK_BOT_TOKEN`, `PUBLIC_URL` | None |

### Installing [P]

A release is one file for a Debian server, made by `make release` or by GitHub after every check and test has passed. It is built on Debian 12 so that it runs there and on 13, has its own Erlang, and has only what is committed. The guide is `docs/install.md`.

- **GitHub** checks each change on `master` and each pull request. A tag with the version, such as `v1.2.3`, also packs the release and installs it on throwaway machines, and then leaves a draft that a person publishes. The tag has to match the version in `mix.exs`. Only the last job may write to the repository, and it runs none of the project's code.
- **`make setup` gets a machine ready** on Debian or Ubuntu: system packages, the languages in `.tool-versions`, the libraries, and the browser for the tests. It says what is missing and asks once before it installs anything, and leaves what is there alone. `make release` finds those languages without a change to anyone's shell.
- **`make release` first says what is missing** on the machine, before the tests take their time.
- **On the server, `make` does everything**: `install`, `upgrade`, `rollback`, `start`, `stop`, `restart`, `check`, `status`, `logs`, `backup`, `backups` and `restore`. What goes wrong is said in words, with what to do.
- **The same release is also a Debian package**, `cloud-scheduler`, made from the tarball by `make deb`. It uses the same script on the server, so an install, an upgrade and going back when that fails work as they do with `make`. A first install starts nothing, because the settings aren't filled in yet. If an upgrade fails, `apt` says so, and the old version runs. The package refuses to replace a newer version that is in use, because a rollback has to take care of the database. It also refuses if a newer one was removed and left its database. It takes over from a tarball. Removing it turns the app off and keeps the settings, the database and the backups. Purging it also deletes the settings, which have the Slack token in them. It never deletes the database or the backups.
- The app runs as a systemd service with a user of its own. It starts with the machine and after a crash, however often. It can write only to `/var/lib/cloud_scheduler`, and can't change its own code or read its settings file.
- Settings are in `/etc/cloud_scheduler.env`, which only root can read. Nothing overwrites them. They are checked before anything is stopped, so a mistake that can be seen beforehand doesn't turn the app off.
- **An upgrade** first checks that the new version works on that machine with those settings, while the old one runs. Then it stops the app, backs up the database, changes the version, and waits until `/health` answers with the new one. If that takes over 2 minutes, or it keeps crashing, or it is interrupted, the old version comes back with the database from the backup. If a power failure cuts it off, the next command that changes something does that, after a backup of how the database is then. If the new version works, it stays.
- **A rollback** keeps the database if both versions have the same migrations. If not, it puts back the one from just before the upgrade. That loses what people did since, so it says so and asks first. The newer database is backed up. After either, a scheduler that was off is still off.
- **A backup** has the whole database. While the app runs, the database itself makes the copy, because its files change together. While it is off, all of `app.db*` is copied. Restoring removes the files of the other database first.
- The last 3 versions and the last 5 automatic backups are kept. Backups that someone asked for are never removed. Root never follows or writes a file in the app's data folder as itself, because the app's user owns it.

## 11. Definition of done and build order

Scenarios that test a **[P]** rule change if that rule does.

### Done means

A piece of work is done when all of these are true:

1. `mix check` passes. It is one command that checks formatting, compiles with warnings as errors, and runs every test, browser tests included.
2. Every scenario the work covers has a test whose name starts with the scenario's ID, such as `"S1 example day"`. Each was seen failing before the code that makes it pass was written.
3. The agent shows the `mix check` output, and screenshots for anything visible. "It works" doesn't count.
4. A fresh reviewer, which didn't write the code, compares the change with this spec and reports only missing requirements and wrong behaviour. Those are fixed.

A test may not be skipped, deleted or loosened to get a pass. If a scenario looks wrong, stop and ask the owner.

### How each layer is tested

| Layer | Test |
|---|---|
| Domain | Call the Ash actions (start, set stop time, stop, handle event, poll, tick) against a real test database and check the resulting records and the calls made to AWS. Don't test the resource definitions themselves. |
| API | Send requests through the whole Phoenix endpoint, header check included. Use [`AshJsonApi.Test`](https://hexdocs.pm/ash_json_api/AshJsonApi.Test.html) only for finer checks, because it can set the user directly and so bypass sign-in. |
| UI | Drive a real browser with [`phoenix_test_playwright`](https://phoenix-test-playwright.hexdocs.pm/PhoenixTest.Playwright.html) 0.19, sending the email header, and save a screenshot at the end of each scenario. |
| Real AWS and Slack | One manual run, the last build step. A fake can't prove IAM permissions. |

Five things make this possible, so they come first in the build:

- a fake provider that records every call and can be told to fail, lag or change an instance's state
- a fake event source, so tests can send, repeat, reorder or withhold events
- a fake notifier that records every message
- a clock that tests can move
- a tick that tests run by calling it, so no test waits for real time

Database tests run one at a time, because SQLite allows one writer.

### Scenarios

"D", "A" and "U" say which layers need a test: domain, API and UI. The default run is 3 hours.

| ID | Given | When | Then | Layers |
|---|---|---|---|---|
| S1 example day | A 09:00 schedule for 180 minutes | A user adds an hour during the run | The stop moves from 12:00 to 13:00, the channel is told at 12:45, one stop is sent at 13:00, and the next day's stop is 12:00 | D, U |
| S2 outside start | A managed instance with no run | It is started in AWS at 15:00 | It gets an 18:00 stop, shown in the app | D, U |
| S3 outside stop | A run due to stop at 18:00 | The instance is stopped in AWS at 16:00 | The run ends as `external_stop` and no stop is sent | D |
| S4 not managed | Running instances with no `InstanceScheduler` tag and with it set to `false` | Any amount of time passes, or a user asks to stop one | No start or stop is ever sent, the API refuses, and the list hides both until "Show unmanaged" is on, then offers no actions | D, A, U |
| S22 tag values | Instances tagged `InstanceScheduler` with words for yes such as `true`, `Yes`, `on` and `1`, with `false` or an unknown word, and with an empty value | The app reads them, then reads them again with a different key and values configured | First only the words for yes are managed, then only those matching the new settings | D |
| S23 taken off the scheduler | A managed instance with an open run and a stop about to be due | Its tag is changed to `false` | The run ends as `unmanaged`, no stop is sent, and the instance leaves the default list | D, U |
| S25 grouping | Instances tagged `prod` with clients `acme` and `globex`, `prod` with no client, `Prod` with `acme`, `dev` with no client, and one with no environment | A user opens the list, then an admin changes the groups to `client` alone | First they are grouped as section 8 describes, with `Prod` and `prod` together and "No environment" last. Then they are grouped by client alone | D, U |
| S5 indefinite | A run due to stop at 18:00 | A user sets it to ∞ | The page shows ∞, the API returns `stop_mode` `indefinite` and no `stop_at`, and at 18:01 no stop or warning has been sent | D, A, U |
| S6 schedule during ∞ | An ∞ run | A schedule fires | The run stays ∞ and no second run is created | D |
| S7 latest stop wins | A run due to stop at 18:00 | A schedule fires that would end at 17:00 | The stop stays 18:00 | D |
| S8 shorten | A run due to stop at 18:00 | A user sets 16:00 | It stops at 16:00 | D, A |
| S9 time in the past | An open run | A user sets a stop time that has passed | It is refused with a clear message and nothing changes | D, A, U |
| S10 late extension | A run due at 18:00 | A user extends it just before the stop is sent, or just after | Before: the extension wins. After: it is refused with an explanation | D, U |
| S11 start and stop now | A stopped managed instance | A user starts it, then stops it | One start and one stop are sent, and the history names the user | D, A, U |
| S12 failed poll | An open run | AWS returns an error for that region | No run ends, nothing is marked `gone`, and the error shows in the app | D, U |
| S13 restart | A stop is due but not sent | The app restarts | One stop is sent | D |
| S14 clock changes | A 09:00 `Europe/London` schedule | The clocks change, in either direction | It still fires at 09:00 local time, once | D |
| S15 scheduled and ad hoc | An instance on a 09:00 weekday schedule, off at 15:00 | A user starts it by hand | It starts with an 18:00 stop, still shows its schedule and next start, and the next weekday's 09:00 start still happens | D, A, U |
| S24 off the schedule | A scheduled instance | A user deletes its only schedule | It no longer shows a schedule, nothing starts it at 09:00, and it can still be started by hand | D, U |
| S16 any user edits | Two users, neither with a special role | One creates a schedule and the other edits it | Both succeed, and the last editor is recorded | A, U |
| S17 no email | A request without the email header | It reaches any page or API route | 401 | A |
| S18 warning order | An instance whose tag names a channel, in an account with a specific one | The first doesn't work | The specific channel is told | D |
| S19 Slack down | A run due to stop | Slack returns an error, or doesn't answer | The stop is still sent on time, and the instance shows which channel wasn't told and why | D, U |
| S20 stop keeps failing | A stop due at 18:00 | AWS refuses every request | The stop is sent at 18:00 and retried at 18:02, 18:06 and 18:14. At 18:15 the error symbol appears and no more are sent. No Slack message is sent. A user can try again | D, U |
| S26 start never confirmed | A requested start that AWS accepts | The instance never leaves `stopped` | After 15 minutes the run is `failed` and the error symbol appears. If it comes on later, the symbol clears and it gets the default stop | D, U |
| S27 events arrive | Instances in two accounts | An event says one was started | Only that instance is read, using its own account's role, and the page updates without a poll | D, U |
| S28 repeated and late events | An instance that was started, then stopped | Its events arrive twice and in the wrong order | The app shows `stopped`, as AWS reports, no run is left open, and no run is recorded twice | D |
| S29 silence | A region with no events | 7 minutes pass, and an instance was started in AWS meanwhile | One poll finds it and gives it a 3-hour stop. A region that had an event 3 minutes ago isn't polled | D |
| S30 one account fails | Two accounts | One role can't be assumed | The Provider accounts page shows that account's error, and the other works normally | D, U |
| S31 can't be controlled | A tagged Spot Instance | A user opens the list, or calls the API to stop it | It is greyed out with no controls, and the API refuses | A, U |
| S32 accounts are restricted | Someone whose email isn't in `ACCOUNT_ADMIN_EMAILS`, or an empty list | They open any accounts page, call the API for accounts, or hold a live connection to the page | They get a 403 with an explanation and see no account's details or link, while instances work as before. A listed person gets in, whatever the case of their email | A, U |
| S33 no accidents | A running instance | A user changes a choice, presses Enter in a field, or clicks a button twice | Nothing changes until the main button is pressed, or the stop is confirmed. A second click does nothing more, also after a refusal | U |
| S34 follow the schedule | A 09:00 to 12:00 schedule, and a run that a user moved to 15:00 | A user goes back to the schedule at 10:00, then tries again after 12:00 | First the stop is 12:00. Then it is refused, and the choice is disabled and says when the next start is | D, A, U |
| S35 nothing moves | An instance open in the panel | The user makes each choice, asks to stop, gets a message, or the instance changes state | No control moves, and a choice the user is making stays as it is | U |
| S36 once | A schedule for one time in the future | The time comes, or passes while the app is down | It starts once, stops after its length, and is gone afterwards while its run stays in the history. After downtime it starts only if its stop is still ahead | D, A, U |
| S37 once, refused | Any instance | A user saves a start in the past, or an API call gives both `cron` and `start_at`, or neither | It is refused with a clear message, and nothing is saved | D, A, U |
| S38 two views | The schedule editor | A user picks weekdays and a time, or types a cron line | Each updates the other, also from a line that weekdays can't show, and the sentence always describes what will be saved | U |
| S39 admin network | `API_LOCAL_ADDR_RANGES` lists a network, IPv4 or IPv6 | Someone connects straight from it, with no email | They can use every page, live connection and API route, accounts included, and what they do is recorded with their address | A, U |
| S40 other networks | The same | Someone connects from any other address, with or without an email header, or claims a listed address in a header | They get a 403 that names their address | A |
| S41 behind a proxy | A proxy whose address is in a listed network | Someone comes through it | They are who the email header says, and no admin. If the proxy isn't in `TRUSTED_PROXIES`, they are refused | A |
| S42 other websites | Someone in an admin network visits a hostile website | It sends a request to the app, or points its own name at the app's address | It is refused | A |
| S43 24-hour clock | A browser set to US English | A user types a time in the schedule editor or after "Until a time", such as `14:30`, `0930`, `25:00` or `2:30 PM` | The first two are taken as 14:30 and 09:30. The others are refused with a clear message, and nothing is saved | D, U |
| S44 says what happened | An instance open in the panel | A user starts it, changes its stop or stops it, live or in a dry run, and AWS accepts or refuses | The panel says what happened, without anything around it moving, until the user goes back or closes it. The choice they made never jumps to another | U |
| S45 starting and stopping | AWS accepts a start or stop, but still reports the old state | The user looks at the list or the panel | They say "Starting" or "Stopping". After a refusal, or in a dry run, they don't. With no events, the new state shows within about 10 seconds of AWS reporting it | D, U |
| S46 minutes for testing | `MINUTES_FOR_TESTING` is `true`, or not set | A user opens an instance | It offers minutes in steps of 1, or hours | U |
| S47 last update | An account that is only polled, and one with events | Someone opens the Provider accounts page | Each region shows when the app last heard from AWS, and whether that was by polling or from EventBridge | U |
| S48 check now | Two accounts, one with a role that can't be assumed | Someone presses Check on one, or Check all, more than once | Each account checked gets new credentials and one poll of every region, and shows how it went. The others aren't touched, and nothing on the page moves | D, U |
| S49 can't be read | A region that can't be read, and one that can | Someone who can't open the accounts looks at the list and the panel | Only the instances in the first have the warning symbol, with the time they were last read and no account details. It clears when reading works again, and no row moves | U |
| S50 adding to ∞ | An instance that is kept on | A user adds hours or minutes and saves | They are asked first, with the time it will stop, counted from now. Nothing changes until they confirm, and Cancel leaves it kept on | U |
| S51 settings | The settings from the environment | An account admin changes some, with and without a mistake, and the app restarts | They count at once and after the restart, and the page says who changed what. A mistake is explained and nothing is saved | D, U |
| S52 settings are restricted | Someone who can't open the accounts | They open the settings page, or hold a live connection to it, or try to change a setting in any other way | They are refused with a 403, see no link, and nothing changes | D, A |
| S53 an account's queue | Two accounts, one with a queue name | An event arrives in the queue of one of its regions, and then the other gets a queue name too | Each is read by ARN, with that account's own role, without a restart. Only the instance in the event is read. With the name taken away, the app stops reading the queue | D, U |
| S54 a queue can't be read | A queue name that is wrong in one region | The app reads the queues and polls | The Provider accounts page says so for that region only, polling carries on, and no instance has the warning symbol. It clears when the queue can be read | D, U |
| S55 upgraded meanwhile | A tab that was opened before an upgrade | It connects to the new version | It loads the same page again, once, and with the new styling | A |
| S56 checked before it is saved | A new account, or an edit that changes what the app reaches | Someone saves it, and AWS accepts or refuses, or they leave meanwhile | It is stored only after AWS has accepted, and then polled. Otherwise nothing is stored, and the form says why without moving. A broken account can still be renamed | D, U |
| S57 switched off | Two accounts, one with a running instance and a schedule | An admin switches that one off, and later on again | They are asked first, and told what nothing will stop. Nothing is read, started, stopped or warned about there, and the other account carries on. It is only switched on if AWS accepts, and then running instances get a stop time | D, U |
| S58 removed | An account with schedules and history | An admin removes it, and later adds the same number again | They are asked first. It is gone from every list, and comes back with its schedules and history, except runs that are too old by then | D, U |
| S59 a region's own time | Instances in regions the app knows, and one it doesn't | Someone adds a schedule | The time zone starts out as the region's own, or as the fallback, and the editor says why. Another can be chosen, nothing moves, and saved schedules keep theirs | D, U |
| S60 on time | A stop and a scheduled start that are due between two ticks, and another account that is slow | Their time comes | They are sent then and not at the next tick. The page says "Stopping" or "Starting" as soon as AWS accepts, and until then that the stop is due | D, U |
| S61 a slow account | Several accounts, one of which doesn't answer or crashes | Stops, starts and polls come due in all of them | The others go out on time, and are polled. The slow one catches up when it answers, and only a crashed one is restarted | D |
| S62 the event log | An account with a queue | Events arrive that the app reads, ignores or can't handle, some more than once, and then the days to keep them pass | Someone who may open the accounts sees each once, with what the app did and why. No line moves until they ask for the new ones. Old ones are gone. Nobody else can open the log | D, A, U |
| S63 own Slack details | Someone whose email on Slack is the one they sign in with, and someone else | They open Account, or type another email or a member ID and press the button | The first is connected already. The second is looked up, saved and sent a test at once. If Slack doesn't know them or can't be asked, nothing is saved, and the page says what to do | D, U |
| S64 a lock | An instance that is on | A user locks it, and then they, another user and an admin try to change it or its schedules, in the app and over the API | Only the first can, and the other is told who has locked it. The admin is told too, and can if they confirm. The lock stays with its holder, who gets a message before a stop. Nothing on the page moves | D, A, U |
| S65 schedules in a modal | Instances with and without schedules | Someone opens the schedules from "Follow the schedule", and adds, edits and removes one, or cancels | One view at a time in one modal, which says what was done. The panel is as it was, and focus is back on Edit | U |
| S66 the time picker | Any time that can be chosen | Someone scrolls, drags, clicks, uses the arrow keys or types | The box and the cron line follow, going round at midnight. Nothing moves and nothing is saved. It fits a phone, above the box if there is no room below, or else beside it, and shorter if it fits nowhere | U |
| S67 what a poll finds | Instances that the app knows, managed and not | Some are created, terminated, started or stopped in AWS without an event, and the app polls | The account's log has one line for each, which says that polling found it and what the app did. Starts and stops count for managed ones only. There is no line for what the app did itself, for what an event already showed, or for the first look at a region | D, U |
| S68 finding a time zone | The schedule editor, and the settings | Someone types part of a time zone's name, and chooses one, or types what no name has, or leaves | The list has only the names with that text. Only a choice or a whole name changes the zone, and anything else puts back the one before. Nothing moves | U |
| S69 test users | `TEST_USERS` names some people, or nobody | Someone on an admin network switches to one, and back, and others try to | Pages, live connections and the API act as that person, and every page says so. Nobody can become anyone else, or switch from elsewhere, and nobody can sign in through the proxy. With nobody named there is no strip, and an earlier choice no longer counts | A, U |
| S70 the list's settings | Instances with several tags, in several states | An admin changes the groups, order, search and filters, and saves, undoes or leaves, and someone else tries to | The preview follows at once, and the list only once it is saved, for everyone and after a restart. Leaving with changes asks first. Nothing on the page moves. Someone who isn't an admin gets a 403 | D, A, U |
| S71 unlock when it stops | A locked instance, with the tick or without | It stops, by the app or outside it, or is terminated, and the holder, another user and an admin start it, change the tick or unlock | With the tick the lock ends at the stop. Without it the lock stays, only the holder or an admin can start the instance, and its schedules still do. Only those two can change the tick or unlock, and an admin is first told whose lock it is. A terminated instance has no lock. Nothing on the page moves | D, A, U |
| S72 AWS details | Instances in two regions, of several types, and one with a tag called `region` | An admin groups, searches and filters by region and instance type, and filters by running or stopped, and an instance then starts | They work as tags do, and are never mixed up with one. Every row and the controls show the instance type. The row of the instance that started stays where it is | D, A, U |
| S73 save beside stop | An instance that is on, and then off | A user chooses each kind of stop, one that is no change, and one that has passed | Save is lit only when it would change something, and a sentence says why not. Stop now stays red and usable beside it, and still asks. Nothing moves | U |
| S74 take time off | An open run | A user takes hours off the stop, to nothing, below it and into the past, in the app and over the API, or someone else keeps it on meanwhile | The words change to "Subtract hours". The new stop counts from the current one. One in the past is refused, and so is one with no stop to take it from | D, A, U |
| S75 more groups | The list settings, with many tags | An admin adds groups up to ten, removes them down to none, double clicks a trash icon, and saves | Only what was chosen counts, and only one group goes at a time. Saving is possible only for a change, and goes back to Settings | D, U |
| S76 lit for a change | The settings, an account, a schedule, one's own warning time | Someone opens the page, changes something and puts it back | Save is lit only while something differs and can be saved, and a line says why not | U |
| S77 who is alerted | Instances that are locked, and that nobody has locked | Their stops come near, or are set or moved when they already are | Each channel is told of each stop once. Only the holder of a lock and subscribers get a message too, at their own time. One that fails doesn't hold up the other | D |
| S78 the alert | A locked instance and one that isn't, in several regions | The channel and the holder are told | The lines are as in section 6, in the region's own time, and no name is read as markup | D |
| S79 one's own warning time | Someone who has chosen none | They choose one and save it, also without Slack | Until then the setting counts, and then theirs. Nothing on the page moves | D, U |
| S80 help | Every "i" | Someone opens it, plays its picture, presses Escape or somewhere else, asked for less movement, or is kept out by a lock | One box at a time, over the page, and nothing moves or changes. The picture plays once by itself, or step by step with reduced motion | U |
| S81 no Slack channel | Accounts whose alerts have a channel to go to, and ones without | An admin opens Provider accounts | Only those without one have the notice, and none has it when there is no Slack | U |
| S82 nearer than one's own time | Someone whose own time is 2 hours | They lock an instance that stops in 90 minutes, or set such a stop, or one nearer than the channel's time or less than a minute away, or Slack is down until the stop | They are told at once, once for each stop, or else as soon as Slack works | D, U |
| S83 off at the stop | A run whose stop passes while the app is off | It comes back a minute, half an hour or days later, also with Slack down, or after someone else stopped the instance | The stop is sent at once. If it is over a minute late, the channel and the lock's holder are told, and otherwise only a holder who was still to be told | D |
| S84 health | The app, running or without its database | A program on the same machine, one elsewhere, and someone through the proxy ask for `/health` | Only the first gets an answer, with the version or a 503 | A |
| S85 a backup | A database with changes that are only in its write-ahead log | A backup is made while the app has it open | The copy is one file with those changes. It never replaces another file | D |
| S86 the settings | Settings with a mistake that the app would only notice later | They are checked | It says which one is wrong | D |
| S87 installing | Throwaway machines with Debian 12 and 13 | Someone installs, upgrades, rolls back, backs up and restores, an upgrade breaks or is interrupted, the app crashes, and the machine restarts | It is as in section 10, and no data is lost but what a rollback or restore said | `make test-install` |
| S88 the history | An instance with many runs, one of them with many changes, and many changes of the settings | Someone asks for older ones, new ones come in, and then the days to keep them pass | Older ones come 50 at a time, and none that is shown goes away. A long run is short until someone asks. Runs that ended too long ago are gone with their actions, an open one never, and changes of the settings stay. Fewer days are never saved without asking | D, U |
| S89 metrics | The app with and without `METRICS_PORT`, or with a port that is taken | Starts, stops, requests to AWS, events and Slack messages work or fail, and something reads `/metrics` | The totals are right and in Prometheus's format. No single instance or person is in them. Without the port there is nothing, and the app always runs | D, A |
| S90 the package | Throwaway machines with Debian 12 and 13 | Someone installs the `.deb`, upgrades, goes back, removes, installs again and purges it, an upgrade breaks, is interrupted or is cut off, the settings have a mistake, and a tarball was there before | It is as in section 10, `dpkg` agrees with what runs unless it says that an upgrade failed, and no data is lost | `make test-install` |
| S91 the sign-in ends | Someone with a page open through the proxy, who has typed something, and an admin who is connected directly | The limit passes while the sign-in is good, after it has ended, or without the page asking. Someone else asks, or the browser sends something over the connection | While it is good, the page and what was typed stay. After it has ended, the page is gone. Without asking, the server ends the connection. Nothing else gives it more time. The admin's has no limit | A, U |
| S92 the channels | Accounts with and without a specific channel, with Override on and off, and instances with and without a channel tag | An admin sets the default channel or changes an account's, with or without a "#", and stops come near. One of the channels doesn't work, or both are the same | The box on the page says who gets the alerts, and that is who gets them, once each. One that fails is tried again alone. Nothing on the pages moves. After the upgrade each account has the channel that it had | D, U |
| S93 alerts on time | Instances in several accounts, and a stop that is set for soon | AWS doesn't answer a poll, 40 locked instances stop at the same time, or Slack says that there are too many messages | Each alert goes out when it is due, without waiting for AWS, for another alert or for the next minute. One that Slack refuses waits as long as it asks, and isn't sent if the stop is moved meanwhile. One that arrived isn't sent again if it can't be saved | D |
| S94 after the stop time | An alert that is due | It has to wait, fails, or looks for the person until the stop time | It isn't sent. The lock's holder is told that the instance was due to stop, and the channels only if the stop was late | D |
| S95 no message | An instance that Sam has locked | An admin stops it with Stop now, also before Sam was told of its stop time, or a start or a stop fails | Nobody gets a message about that | D |
| S96 a silent instance | Instances with and without the tag, with values that do and don't mean yes | Their stops come near or are late, or the tag goes on or off | No channel is told about one that is silent, and its page says so. Whoever has locked it is told as always | D, U |
| S97 the tag for a channel | Instances in several accounts, with the tag that names a channel. Or an app from before the setting, whose accounts had no tag, the same one or different ones | An admin sets, changes or empties its key, or the app is upgraded | One key counts for every account. After an upgrade a shared one is kept. Different ones are named in a notice until an admin chooses, and nothing moves when it goes | D, U |
| S98 the silent mark | Instances with and without the tag that silences, some with long names | The tag goes on, or an admin sets or empties its key, while the list or the panel is open | The silenced ones have the bell, with its words, and nothing else on the page moves. Without a Slack token nobody sees it | U |
| S99 subscribing | Instances that are on, off, silent or locked by someone else, and several users | They subscribe, lock, change the tick or unsubscribe, in the app and over the API, and the stop comes near, is moved, is late or is made with Stop now. Or the app is upgraded from a version where only the lock's holder got messages | Each subscriber is told by the same rules as the holder of a lock, once for each stop, and again if they subscribe afresh. With the tick the subscription ends when the instance stops. Everyone only sees their own. The controls never name Slack, and nothing on the page moves. After the upgrade nobody is told twice or forgotten | D, A, U |
| S21 dry run | `POWER_ACTIONS` is `dry_run` | Starts and stops come due | The provider's `start` and `stop` are never called, and the log shows what would have happened | D |

### Enforcing it

- `mix check.fast` is `mix check` without the browser tests. A Claude Code [Stop hook](https://code.claude.com/docs/en/best-practices.md#enforce-the-check-with-a-stop-hook) runs it and sends the agent back to work on failure. The hook has a block limit, so it is a strong nudge and not a guarantee. The full `mix check` is still required for "done".
- A read-only reviewer in `.claude/agents/reviewer.md`, with only the Read, Grep and Glob tools, does step 4.
- The agent's AWS access while building should be none at all. The fake provider is enough until the last step.

### Build order

Each step is done only when it meets the definition above for its scenarios.

| Step | Delivers | Scenarios |
|---|---|---|
| 1. Skeleton | App, database, header sign-in, the five test tools above, `mix check`, the hook, the reviewer, CLAUDE.md with the real commands | S17 |
| 2. Inventory | Several accounts with assumed roles, events, quiet-period polling, managed tag, grouped instance list | S4, S12, S22, S25, S27 to S31 |
| 3. Runs | Start, extend, ∞, stop, reconciling, failures, dry run, over the API and UI | S2, S3, S5, S8 to S11, S13, S20, S21, S23, S26, S32 |
| 4. Schedules | Recurring runs and their editor, then the Manage panel | S6, S7, S14 to S16, S24, S33 to S38, S43 to S62, S64 to S76, S80, S88 |
| 5. Slack | Warnings | S1, S18, S19, S63, S77 to S79, S81 to S83, S92 to S99 |
| 6. Live check | A person with access to AWS and Slack runs it, following `docs/live-check.md`. They choose a throwaway tagged EC2 instance in an account other than the app's own. In live mode, and with events arriving through the queue, including from a region other than the app's own: start it, extend it, let it stop, receive the warning, confirm that AWS refuses to stop an untagged one, and confirm that the app leaves one tagged `false` alone | Manual, with the AWS and Slack results recorded |
| Installing | One file for a server, and `make` there, or a Debian package | S84 to S87, S90 |
| Sign-in check | An open page loses access when the sign-in ends | S91 |
| Metrics | Totals for Prometheus, on a port of their own | S89 |

### Replacing an older scheduler

This app's schedules can replace a system crontab that starts and stops instances. Nothing is imported.

**[P]** At go-live, in this order: add the schedules in the new app by hand, check them in dry run, remove the old crontab entries and stop the older scheduler, then set `POWER_ACTIONS=live`. Running both live would let the older one stop an instance that someone had extended in the new one.

## 12. Still open

**Are the timings right?** 7 minutes of quiet before a poll, and 2 minutes before the first retry (section 5).

The grouping tag keys are assumed to be lower case.

