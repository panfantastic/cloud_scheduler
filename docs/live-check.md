# Live check on AWS

This guide sets the scheduler up with real AWS and Slack, and tries it on two instances
that you can throw away. You run all of it yourself. Nobody has run it before, so please
note anything that differs.

It starts in a **dry run**, where the scheduler reads from AWS but starts and stops
nothing. Going live is a step of its own, part 6.

**Read this first.** Once live, the scheduler gives a 3-hour stop to every running
instance that has its tag, even one that was started somewhere else. So this guide uses a
separate tag, `InstanceScheduler_Check`, that only your test instances have. Your real tag
comes in at the very end. It is `InstanceScheduler` here. If yours is different, use that
in its place in part 8.

| Part | Changes anything in AWS? |
|---|---|
| 1. Test instances | Makes two or three small instances |
| 2. Roles | Makes two roles |
| 3. Install the scheduler | No |
| 4. Dry run | No |
| 5. What AWS allows | No |
| 6. Go live | Starts and stops the test instances |
| 7. Fast updates | Makes a queue and event rules |
| 8. Switch to your real tag and accounts | Starts and stops your real instances |

## Words used here

- **App account**: the AWS account with the machine that the scheduler runs on.
- **Target account**: an AWS account with instances to start and stop. For this check,
  use a different one from the app account.

Commands that start with `aws` need the AWS command line, signed in to the account named
above them. Set these first in each terminal, with your own values:

```
APP_ACCOUNT=111111111111
TARGET_ACCOUNT=222222222222
REGION=eu-west-1
TAG=InstanceScheduler_Check
```

The first two are the accounts' numbers, and `REGION` is where the test instances are.

## 1. Make the test instances

In the target account, open [EC2, Launch instance](https://console.aws.amazon.com/ec2/home#LaunchInstances:)
and make two small Amazon Linux instances, such as `t3.micro`. They need no key pair and
no open ports.

| Name | Tags to add | What it is for |
|---|---|---|
| `check-tagged` | `InstanceScheduler_Check` = `true` | Being started and stopped |
| `check-untagged` | None | Proving that AWS refuses to stop it |

To test your Slack channel tag as well, add that tag to `check-tagged`. Then **stop**
`check-tagged`, and leave `check-untagged` running. Note both instance IDs.

## 2. Make the roles

### In the app account: the scheduler's own role

It can do only one thing: become the role in each target account.

```
cat > app-trust.json <<EOF
{"Version": "2012-10-17", "Statement": [{
  "Effect": "Allow",
  "Principal": {"Service": "ec2.amazonaws.com"},
  "Action": "sts:AssumeRole"
}]}
EOF

cat > app-policy.json <<EOF
{"Version": "2012-10-17", "Statement": [{
  "Effect": "Allow",
  "Action": "sts:AssumeRole",
  "Resource": "arn:aws:iam::${TARGET_ACCOUNT}:role/instance-scheduler-target"
}]}
EOF

aws iam create-role --role-name instance-scheduler-app \
  --assume-role-policy-document file://app-trust.json
aws iam put-role-policy --role-name instance-scheduler-app \
  --policy-name assume-targets --policy-document file://app-policy.json
aws iam create-instance-profile --instance-profile-name instance-scheduler-app
aws iam add-role-to-instance-profile --instance-profile-name instance-scheduler-app \
  --role-name instance-scheduler-app
```

Then attach it to the machine that will run the scheduler: in the EC2 console, select the
instance, then **Actions**, **Security**, **Modify IAM role**. If that machine already has
a role, add `app-policy.json` to that one instead, and use its name below.

Add more target accounts later by making `Resource` a list. Read the end of part 8 before
you do.

### In the target account: the role that starts and stops

AWS itself refuses to start or stop anything without the tag. It only checks that the tag
exists. The scheduler checks its value.

```
cat > target-trust.json <<EOF
{"Version": "2012-10-17", "Statement": [{
  "Effect": "Allow",
  "Principal": {"AWS": "arn:aws:iam::${APP_ACCOUNT}:role/instance-scheduler-app"},
  "Action": "sts:AssumeRole"
}]}
EOF

cat > target-policy.json <<EOF
{"Version": "2012-10-17", "Statement": [
  {"Sid": "Look", "Effect": "Allow", "Action": "ec2:DescribeInstances", "Resource": "*"},
  {"Sid": "StartAndStopTagged", "Effect": "Allow",
   "Action": ["ec2:StartInstances", "ec2:StopInstances"],
   "Resource": "arn:aws:ec2:*:${TARGET_ACCOUNT}:instance/*",
   "Condition": {"Null": {"aws:ResourceTag/${TAG}": "false"}}}
]}
EOF

aws iam create-role --role-name instance-scheduler-target \
  --assume-role-policy-document file://target-trust.json
aws iam put-role-policy --role-name instance-scheduler-target \
  --policy-name start-and-stop --policy-document file://target-policy.json
```

`"Null": "false"` means "the tag is there".

**Encrypted disks.** If an instance's disks use your own KMS key, it can only be started
if the role may use that key. Add this statement, with the key's ARN:

```
{"Sid": "StartWithEncryptedDisks", "Effect": "Allow", "Action": "kms:CreateGrant",
 "Resource": "arn:aws:kms:REGION:ACCOUNT:key/KEY-ID",
 "Condition": {"Bool": {"kms:GrantIsForAWSResource": "true"}}}
```

**External ID.** If your trust policies ask for an STS external ID, keep that. The
scheduler has a field for it.

## 3. Install the scheduler

It runs on the Linux machine that has the role from part 2, which has to be an EC2
instance. To try it from a machine outside AWS first, see
[Run it with a test AWS account](test-account.md).

### Build it

On a machine with the same kind of processor and the same Linux version, with the tools
that the [README](../README.md) lists, run this in a fresh clone:

```
export MIX_ENV=prod
mix deps.get --only prod
mix assets.setup
mix compile
mix assets.deploy
mix release
tar -czf cloud_scheduler.tar.gz -C _build/prod/rel cloud_scheduler
```

Copy `cloud_scheduler.tar.gz` to the machine that will run it. That one doesn't need
Erlang or Elixir, only a few system packages. They are the `run` part of
[`requirements.yml`](../requirements.yml):

```
sudo apt-get install ca-certificates openssl libstdc++6 libtinfo6
```

### Unpack it

```
sudo useradd --system --shell /usr/sbin/nologin scheduler
sudo tar -xzf cloud_scheduler.tar.gz -C /opt
sudo chown -R scheduler: /opt/cloud_scheduler
```

### Settings

Make `/etc/cloud_scheduler.env` readable by root only, because it has secrets:

```
sudo install -m 600 /dev/null /etc/cloud_scheduler.env
sudo nano /etc/cloud_scheduler.env
```

```
PHX_SERVER=true
DATABASE_PATH=/var/lib/cloud_scheduler/app.db
SECRET_KEY_BASE=
PUBLIC_URL=http://192.0.2.10:4000
LISTEN_IP=0.0.0.0
API_LOCAL_ADDR_RANGES=198.51.100.0/24
POWER_ACTIONS=dry_run
MANAGED_TAG_KEY=InstanceScheduler_Check
SLACK_BOT_TOKEN=
```

- `SECRET_KEY_BASE`: paste what `openssl rand -base64 48` prints.
- `PUBLIC_URL`: the address you will open. The links in Slack use it.
- `API_LOCAL_ADDR_RANGES`: the network you connect from. Everyone in it is an admin, so
  keep it small. The machine's security group must let the same network reach port 4000.
- `SLACK_BOT_TOKEN`: from the [Slack guide](slack.md). Do its parts 1 to 3 now.
- **With oauth2-proxy**, leave out `LISTEN_IP` and `API_LOCAL_ADDR_RANGES`, set
  `PUBLIC_URL` to the proxy's address, and set `ACCOUNT_ADMIN_EMAILS` to your email. If
  the proxy is on another machine, keep `LISTEN_IP`, set `TRUSTED_PROXIES` to the proxy's
  address, and let only the proxy reach port 4000. You need the proxy
  to test direct messages on Slack. Someone who connects straight has no email, so they get
  none.

### Start it

Make `/etc/systemd/system/cloud_scheduler.service`:

```
[Unit]
Description=Instance scheduler
After=network-online.target
Wants=network-online.target

[Service]
User=scheduler
EnvironmentFile=/etc/cloud_scheduler.env
Environment=HOME=/var/lib/cloud_scheduler
Environment=RELEASE_DISTRIBUTION=none
StateDirectory=cloud_scheduler
ExecStart=/opt/cloud_scheduler/bin/cloud_scheduler start
Restart=on-failure

[Install]
WantedBy=multi-user.target
```

```
sudo systemctl daemon-reload
sudo systemctl enable --now cloud_scheduler
sudo journalctl -u cloud_scheduler -f
```

The last command shows the log. Keep it open in its own terminal for the rest of the
check. If a setting is wrong, the scheduler doesn't start, and the log says which one.

Open `PUBLIC_URL` in your browser.

- [ ] The page opens, and has a notice that says "Dry run: starts and stops are only
      written to the log. Nothing is sent to AWS."

If you are refused, the page and the log say which address the scheduler saw.

**If that notice is missing, stop here.** The scheduler is live.

## 4. Dry run

### Add the target account

Open **Provider accounts**, then **Add account**:

| Field | What to enter |
|---|---|
| Name | Any name, such as `Check` |
| AWS account number | The target account's number |
| Role ARN | `arn:aws:iam::TARGET_ACCOUNT:role/instance-scheduler-target`, with the number filled in |
| STS external ID | Empty, unless your trust policy asks for one |
| Regions, with commas between | The test instances' region |
| Tag that names a Slack channel | Your tag's key, such as `slack_channel` |
| Default Slack channel | The channel you tested in the Slack guide |

Click **Save**. The scheduler asks AWS first, which can take a few seconds. If that doesn't
work, it saves nothing and says why under the button. The table below explains the errors.

- [ ] Within a minute or two, **Last update** on the Provider accounts page has a time and says
      "Polling", and **Last error** is empty.
- [ ] **Instances** lists `check-tagged` as stopped, and doesn't list `check-untagged`.
- [ ] After you tick **Show unmanaged**, `check-untagged` is there too.

| Last error says | Likely reason |
|---|---|
| The app has no AWS credentials of its own | The role isn't attached to the machine. If the scheduler runs in a container on it, raise the instance's metadata hop limit to 2. Outside AWS, see [the test account guide](test-account.md#1-sign-in-to-aws) |
| Can't assume ... AccessDenied | The role ARN, the trust policy, the external ID or `app-policy.json` is wrong |
| UnauthorizedOperation | `target-policy.json` is missing or wrong |

### Pretend to start it

Click **Manage** next to `check-tagged`, choose how long, then click the **Turn on**
button.

- [ ] The log says "Dry run: would have sent a start to", with the instance.
- [ ] Its history says "Dry run, so nothing was sent".
- [ ] In the EC2 console, `check-tagged` is still stopped.

## 5. Check what AWS allows

This proves that AWS itself protects untagged instances. `--dry-run` here is AWS's own:
it answers whether you could, and does nothing.

On the scheduler's machine, with the AWS command line installed, set `TARGET_ACCOUNT` and
`REGION` as at the top. Then become the target role in this terminal only:

```
read -r AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN < <(
  aws sts assume-role --role-session-name live-check \
    --role-arn "arn:aws:iam::${TARGET_ACCOUNT}:role/instance-scheduler-target" \
    --query 'Credentials.[AccessKeyId,SecretAccessKey,SessionToken]' --output text)
export AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN

aws ec2 stop-instances --dry-run --region "${REGION}" --instance-ids i-UNTAGGED
aws ec2 stop-instances --dry-run --region "${REGION}" --instance-ids i-TAGGED
```

- [ ] For `check-untagged`, the answer has `UnauthorizedOperation`.
- [ ] For `check-tagged`, the answer has `DryRunOperation`, which means it would have worked.

Close that terminal. **If the untagged one wasn't refused, don't go live.** Something else
gives the role more access.

## 6. Go live

From here the scheduler really starts and stops instances that have
`InstanceScheduler_Check`.

1. On **Instances**, without **Show unmanaged**, check that you see only `check-tagged`.
   Anything else listed there will be stopped too.
2. In `/etc/cloud_scheduler.env`, change `POWER_ACTIONS=dry_run` to `POWER_ACTIONS=live`.
3. Run `sudo systemctl restart cloud_scheduler`, and load the page again.

- [ ] The "Dry run" notice is gone.

To go back at any time, change it to `dry_run` and restart. An instance that is running
then stays on.

### Start, warn, extend, stop

This takes about 40 minutes, mostly waiting. If you came through oauth2-proxy, first open
**Account**. It should say that you are connected to Slack. If not, type the email or member
ID that you have on Slack, and click **Connect and send a test**.

1. Click **Manage** next to `check-tagged`. Choose **Until a time**, about 20 minutes from
   now, and click **Turn on until ...**.
   - [ ] It goes to Running here within a few minutes, and in the EC2 console.
   Then click **Lock**.
2. Wait about 5 minutes, until 15 minutes before the stop.
   - [ ] A message arrives in the channel, with the right time and time zone. Through
         oauth2-proxy you also get a direct message.
3. Click the link in the warning.
   - [ ] The instance's page opens, and nothing has changed.
4. Choose **Until a time**, about 20 minutes from now, and click **Save**.
   - [ ] The new stop time shows.
5. Wait about 5 minutes.
   - [ ] A second warning arrives, with the new time.
6. Wait for the stop.
   - [ ] It stops within a minute or two of its time in the EC2 console. The scheduler shows
         it as Stopping, and as Stopped about a minute after the console does.
   - [ ] The history shows the start, the new stop time and the stop, and who did them.

### Stop now

1. Turn `check-tagged` on again, for any length.
2. When it is Running, click **Back to the choices**, then **Stop now**.
   - [ ] It asks first, and nothing happens until you confirm.
   - [ ] After you confirm, it stops.
3. Wait until the scheduler itself shows it as Stopped, which can take about a minute
   longer than the EC2 console. If you start it before that, the scheduler stops it again.

### Started somewhere else

1. In the EC2 console, start `check-tagged`.
   - [ ] Within about 7 minutes it is Running here, with a stop 3 hours after the scheduler
         first saw it.

### Tagged `false`

1. While it runs, change its `InstanceScheduler_Check` tag to `false` in the EC2 console.
   - [ ] Within about 7 minutes it leaves the list, and is under **Show unmanaged**.
   - [ ] It keeps running after its stop time. You can check that 3 hours later.
2. Set the tag back to `true` if you go on to part 7.

## 7. Hear about changes at once

Without this, the scheduler asks AWS about every account at least every 7 minutes, and
that is enough to work. With it, changes arrive within seconds. You can leave it for
later, but the live check isn't complete without it.

In each region with instances, EventBridge rules put the account's EC2 events in an SQS
queue. The scheduler reads that queue with the account's role. The queue has the same name
in every region, and that name is all the scheduler needs.

For the live check, do this in a region other than the one the scheduler itself runs in. If
`REGION` is the same one, launch another `check-tagged` in a different region, add that
region to the account, and do this part there too.

### In the target account

Make the queue and its rules, once for each region with instances:

```
cat > queue.json <<EOF
{"Policy": "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Principal\":{\"Service\":\"events.amazonaws.com\"},\"Action\":\"sqs:SendMessage\",\"Resource\":\"arn:aws:sqs:${REGION}:${TARGET_ACCOUNT}:instance-scheduler\",\"Condition\":{\"ArnEquals\":{\"aws:SourceArn\":[\"arn:aws:events:${REGION}:${TARGET_ACCOUNT}:rule/instance-scheduler-states\",\"arn:aws:events:${REGION}:${TARGET_ACCOUNT}:rule/instance-scheduler-tags\"]}}}]}"}
EOF

cat > states.json <<EOF
{"source": ["aws.ec2"], "detail-type": ["EC2 Instance State-change Notification"]}
EOF

cat > tags.json <<EOF
{"source": ["aws.tag"], "detail-type": ["Tag Change on Resource"],
 "detail": {"service": ["ec2"], "resource-type": ["instance"]}}
EOF

aws sqs create-queue --region "${REGION}" --queue-name instance-scheduler \
  --attributes file://queue.json

for RULE in states tags; do
  aws events put-rule --region "${REGION}" --name "instance-scheduler-${RULE}" \
    --event-pattern "file://${RULE}.json"
  aws events put-targets --region "${REGION}" --rule "instance-scheduler-${RULE}" \
    --targets "Id=queue,Arn=arn:aws:sqs:${REGION}:${TARGET_ACCOUNT}:instance-scheduler"
done
```

Then let the scheduler's role read the queues, once for all regions:

```
cat > queue-policy.json <<EOF
{"Version": "2012-10-17", "Statement": [{
  "Effect": "Allow",
  "Action": ["sqs:ReceiveMessage", "sqs:DeleteMessage"],
  "Resource": "arn:aws:sqs:*:${TARGET_ACCOUNT}:instance-scheduler"
}]}
EOF

aws iam put-role-policy --role-name instance-scheduler-target \
  --policy-name read-events --policy-document file://queue-policy.json
```

### In the scheduler

On the **Provider accounts** page, click **Edit** on the account. Enter `instance-scheduler` as the
**SQS event queue name**, and click **Save**. It needs no restart. The
scheduler tries the queue first, and saves nothing if it can't read it in any region.

- [ ] A minute later, there is no error about the event queue for any region. If there is,
      the scheduler tries again every 30 seconds, so it goes away once you have fixed it.
- [ ] Start or stop `check-tagged` in the EC2 console. The scheduler shows it within
      seconds.
- [ ] Repeat "Start, warn, extend, stop" from part 6. Everything shows within seconds.
- [ ] Change one of its tags. That shows within seconds too.
- [ ] On the Provider accounts page, **Last update** says "EventBridge" for that region.
- [ ] Click **Events** on the account. Each change is there, with what the scheduler did. If
      one is missing, the rule or the queue's policy in that region didn't let it through.

| Last error says | What to do |
|---|---|
| Can't read the event queue: ... NonExistentQueue or QueueDoesNotExist | That region has no queue with this name |
| Can't read the event queue: ... AccessDenied | `queue-policy.json` isn't on the role, or names another queue |
| Can't read the event queue: Can't delete from it: ... | `sqs:DeleteMessage` is missing from `queue-policy.json` |

For another account, do all of this part again there.

### One queue for every account

**You can skip this.** It is for when you would rather have one queue than one in each
region. Every account sends its events to an EventBridge bus in the app account, which puts
them in one queue there. Use it instead of the queues above, and leave the account's queue
name empty.

In the app account:

`HUB` is the region for the queue.

```
HUB=eu-west-2

cat > pattern.json <<EOF
{"account": ["${TARGET_ACCOUNT}"],
 "detail-type": ["EC2 Instance State-change Notification", "Tag Change on Resource"]}
EOF

cat > queue.json <<EOF
{"Policy": "{\"Version\":\"2012-10-17\",\"Statement\":[{\"Effect\":\"Allow\",\"Principal\":{\"Service\":\"events.amazonaws.com\"},\"Action\":\"sqs:SendMessage\",\"Resource\":\"arn:aws:sqs:${HUB}:${APP_ACCOUNT}:instance-scheduler\",\"Condition\":{\"ArnEquals\":{\"aws:SourceArn\":\"arn:aws:events:${HUB}:${APP_ACCOUNT}:rule/instance-scheduler\"}}}]}"}
EOF

aws sqs create-queue --region "${HUB}" --queue-name instance-scheduler \
  --attributes file://queue.json
aws events put-permission --region "${HUB}" --statement-id "scheduler-${TARGET_ACCOUNT}" \
  --action events:PutEvents --principal "${TARGET_ACCOUNT}"
aws events put-rule --region "${HUB}" --name instance-scheduler \
  --event-pattern file://pattern.json
aws events put-targets --region "${HUB}" --rule instance-scheduler \
  --targets "Id=queue,Arn=arn:aws:sqs:${HUB}:${APP_ACCOUNT}:instance-scheduler"
```

Let the scheduler read the queue:

```
cat > app-queue-policy.json <<EOF
{"Version": "2012-10-17", "Statement": [{
  "Effect": "Allow",
  "Action": ["sqs:ReceiveMessage", "sqs:DeleteMessage"],
  "Resource": "arn:aws:sqs:${HUB}:${APP_ACCOUNT}:instance-scheduler"
}]}
EOF

aws iam put-role-policy --role-name instance-scheduler-app \
  --policy-name read-events --policy-document file://app-queue-policy.json
```

In each target account:

Set `HUB` to the same region as above. Make the role once:

```
cat > events-trust.json <<EOF
{"Version": "2012-10-17", "Statement": [{
  "Effect": "Allow",
  "Principal": {"Service": "events.amazonaws.com"},
  "Action": "sts:AssumeRole"
}]}
EOF

cat > events-policy.json <<EOF
{"Version": "2012-10-17", "Statement": [{
  "Effect": "Allow",
  "Action": "events:PutEvents",
  "Resource": "arn:aws:events:${HUB}:${APP_ACCOUNT}:event-bus/default"
}]}
EOF

aws iam create-role --role-name instance-scheduler-events \
  --assume-role-policy-document file://events-trust.json
aws iam put-role-policy --role-name instance-scheduler-events \
  --policy-name send-events --policy-document file://events-policy.json
```

Then make the rules, once for each region with instances:

```
cat > states.json <<EOF
{"source": ["aws.ec2"], "detail-type": ["EC2 Instance State-change Notification"]}
EOF

cat > tags.json <<EOF
{"source": ["aws.tag"], "detail-type": ["Tag Change on Resource"],
 "detail": {"service": ["ec2"], "resource-type": ["instance"]}}
EOF

for RULE in states tags; do
  aws events put-rule --region "${REGION}" --name "instance-scheduler-hub-${RULE}" \
    --event-pattern "file://${RULE}.json"
  aws events put-targets --region "${REGION}" --rule "instance-scheduler-hub-${RULE}" \
    --targets "Id=hub,Arn=arn:aws:events:${HUB}:${APP_ACCOUNT}:event-bus/default,RoleArn=arn:aws:iam::${TARGET_ACCOUNT}:role/instance-scheduler-events"
done
```

Don't make these two rules in the app account's own `HUB` region. Its events are already
on that bus.

Put the queue's ARN in `/etc/cloud_scheduler.env`, and restart:

```
EVENT_QUEUE_ARNS=arn:aws:sqs:REGION:APP_ACCOUNT:instance-scheduler
```

To add another target account, add its number to `account` in `pattern.json`, and run
`put-permission` and `put-rule` again for it.

## 8. Switch to your real tag and accounts

**Do this in a dry run first**, to see what would be stopped before anything is.

1. In `/etc/cloud_scheduler.env`, set `POWER_ACTIONS=dry_run` and
   `MANAGED_TAG_KEY=InstanceScheduler`.
2. In each target account, change `InstanceScheduler_Check` to `InstanceScheduler` in the role's
   policy: set `TAG=InstanceScheduler`, then run the part 2 commands that make
   `target-policy.json` and `put-role-policy` again.
3. Restart the scheduler, and wait for a **Last update** on every region.
4. On the **Provider accounts** page, add every other real account and region. Each account needs
   its own role from part 2, and has to be in the app role's `Resource` list. Wait for a
   **Last update** on each region, with no **Last error**.
5. If another scheduler does this job now, add its schedules here, on each instance's page under **Add a
   schedule**. Leave the dry run going until at least one has come round, and check that
   the log says "Dry run: would have sent a start to" for it.
6. Look at **Instances**. Every running one has a stop time, 3 hours or less from now.
   **Once you go live, those stop times are real.**
   - For one that must stay on for now, open **Manage**, choose **Keep on**, and click
     **Save**. That lasts until the instance is next stopped. If it is then
     started outside the scheduler, it gets a 3-hour stop.
   - For one that must always stay on, change its tag to `false` in AWS.
7. If there is an older scheduler, stop it and remove its crontab entries. If both run, it can
   stop an instance that someone has extended here.
8. Go live when no stop on the list is less than 20 minutes away. If one is, move it to at
   least 20 minutes from now, or wait until it has passed. The dry run may already have
   logged its warning, and then none is sent to Slack. For one that someone has locked, that
   can be up to 2 hours before the stop, because people choose when they get their own message.
9. Set `POWER_ACTIONS=live` and restart.

**Adding an account or a region later** is like going live again, because its running
instances get a 3-hour stop as soon as the scheduler sees them. Set
`POWER_ACTIONS=dry_run` and restart first. Then do steps 4, 6, 8 and 9. While the dry run
is on, nothing is started or stopped in the other accounts either, so choose a quiet time.

## Tidy up

Terminate `check-tagged` and `check-untagged` in the EC2 console. Keep the roles, the
queues and the rules, because the scheduler uses them.

## Record the result

Note the date, the scheduler's commit, and which boxes you ticked. If one didn't come out
as written, keep the log from around that time:
`sudo journalctl -u cloud_scheduler --since "1 hour ago"`. Check that the log has no
secrets in it before you share it.
