# Run it with a test AWS account

The quickest way to see the scheduler work with real instances: one AWS account, from any
Linux machine, without Slack or an event queue. The machine doesn't have to be in AWS.
When you set it up for real, follow the [live-check guide](live-check.md) instead.

`mix phx.server` always uses made-up instances. Real AWS needs the production build, which
has its own folder and settings here, so the two can't be mixed up. It starts in a **dry
run**, where it reads from AWS but starts and stops nothing.

Use an account with nothing important in it. Once you go live, the scheduler gives a
3-hour stop to every running instance whose `InstanceScheduler` tag says yes: `true`, `t`,
`yes`, `y`, `on` or `1`.

## 1. Sign in to AWS

Install the [AWS command line](https://docs.aws.amazon.com/cli/latest/userguide/getting-started-install.html),
version 2.32 or later. Then sign in, in the way that you sign in to the AWS console. Both
ways give you an address to open in a browser on any computer.

**With a user name and password:**

```
aws login --remote --profile scheduler-login
```

**With IAM Identity Center (SSO):**

```
aws configure sso --use-device-code --profile scheduler-login
```

Don't use the account's root user, because AWS doesn't let it take on a role. An IAM user
that isn't an administrator needs AWS's `SignInLocalDevelopmentAccess` policy for the
first way, and permission to make roles.

Then let the scheduler use that sign-in. It asks the AWS command line for short-lived
credentials, and for new ones before they run out, so no lasting key is stored:

```
cat >> ~/.aws/credentials <<'EOF'

[instance-scheduler]
credential_process = aws configure export-credentials --profile scheduler-login --format process
EOF
chmod 600 ~/.aws/credentials
```

Run that block only once, because the file may not have the same section twice. If you
already had files in `~/.aws`, take out any lines that start with `#` and any setting with
an empty value, such as `s3 =`. The scheduler can't read a file that has them.

## 2. Make the role

The scheduler never uses your own permissions on instances. It takes on this role, which
can only look at instances, and start and stop the ones with the tag.

```
export AWS_PROFILE=scheduler-login
ACCOUNT=$(aws sts get-caller-identity --query Account --output text)
echo "$ACCOUNT"
```

**Check that this is your test account.** Then:

```
cat > trust.json <<EOF
{"Version": "2012-10-17", "Statement": [{
  "Effect": "Allow",
  "Principal": {"AWS": "arn:aws:iam::${ACCOUNT}:root"},
  "Action": "sts:AssumeRole"
}]}
EOF

cat > policy.json <<EOF
{"Version": "2012-10-17", "Statement": [
  {"Effect": "Allow", "Action": "ec2:DescribeInstances", "Resource": "*"},
  {"Effect": "Allow",
   "Action": ["ec2:StartInstances", "ec2:StopInstances"],
   "Resource": "arn:aws:ec2:*:${ACCOUNT}:instance/*",
   "Condition": {"Null": {"aws:ResourceTag/InstanceScheduler": "false"}}}
]}
EOF

aws iam create-role --role-name instance-scheduler-test \
  --assume-role-policy-document file://trust.json
aws iam put-role-policy --role-name instance-scheduler-test \
  --policy-name start-and-stop --policy-document file://policy.json
```

`:root` here doesn't mean the root user. It means anyone in the account whose own
permissions let them take on the role, as an administrator's do.

Wait about ten seconds, then check that you can take it on:

```
aws sts assume-role --role-session-name test --query AssumedRoleUser.Arn --output text \
  --role-arn "arn:aws:iam::${ACCOUNT}:role/instance-scheduler-test"
```

It should print one line that ends in `instance-scheduler-test/test`.

## 3. Make a test instance

In the [EC2 console](https://console.aws.amazon.com/ec2/home#LaunchInstances:), launch a
small Amazon Linux instance, such as `t3.micro`. Give it the tag `InstanceScheduler` with
the value `true`. It needs no key pair and no open ports. When it is running, stop it.

If its disk uses your own KMS key, see "Encrypted disks" in the
[live-check guide](live-check.md#2-make-the-roles).

## 4. Build the real version

You need what the [README](../README.md#try-it) lists. In a fresh clone, in its own folder:

```
export MIX_ENV=prod
mix deps.get --only prod
mix assets.setup
mix compile
mix assets.deploy
mix release
```

## 5. Settings

```
mkdir -p -m 700 ~/scheduler-test
cat > ~/scheduler-test/settings.env <<EOF
AWS_PROFILE=instance-scheduler
POWER_ACTIONS=dry_run
PHX_SERVER=true
PORT=4001
PUBLIC_URL=http://192.0.2.10:4001
LISTEN_IP=0.0.0.0
API_LOCAL_ADDR_RANGES=192.0.2.50/32
DATABASE_PATH=$HOME/scheduler-test/app.db
SECRET_KEY_BASE=$(openssl rand -base64 48)
RELEASE_DISTRIBUTION=none
EOF
chmod 600 ~/scheduler-test/settings.env
```

Then change two of them:

- `PUBLIC_URL`: this machine's address, as you open it in your browser.
- `API_LOCAL_ADDR_RANGES`: the address or network of the computer you use. Everyone in it
  can start and stop your test instances, so keep it small.

### Try it as several people

Add a line such as this to `settings.env`, to act as other people without a sign-in proxy:

```
TEST_USERS=ann@example.com,bob@example.com
```

Every page then has a strip at the top that says who you are acting as, with a button for
each person and one for yourself. They aren't admins, unless you add them to
`ACCOUNT_ADMIN_EMAILS`. To be two people at once, open the app in a private window too.

This is only for a test copy. While it is set, nobody can sign in through oauth2-proxy.

### Warnings and events

Without `SLACK_BOT_TOKEN` there are no warnings before a stop. Without an event queue the
scheduler asks AWS instead, so a change made outside it can take about 7 minutes to show.

You can add a queue once the rest works. Set these first, in the terminal from step 2, with
your test instance's region:

```
TARGET_ACCOUNT="$ACCOUNT"
REGION=eu-west-1
```

Then follow [part 7 of the live-check guide](live-check.md#7-hear-about-changes-at-once).
Its role `instance-scheduler-target` is your `instance-scheduler-test`, and its
`check-tagged` is your test instance.

## 6. Start it, in a dry run

Closing the terminal stops the scheduler, so use `tmux` if you have it. In the folder where
you built it:

```
(
  set -a; . ~/scheduler-test/settings.env; set +a
  _build/prod/rel/cloud_scheduler/bin/cloud_scheduler start
)
```

To stop it, press Ctrl+C twice.

Open `PUBLIC_URL`. Don't use `localhost` or an SSH tunnel, because connections from the
machine itself count as the sign-in proxy's. For a browser on the same machine, use the
machine's network address in both settings.

- [ ] The page says "Dry run: starts and stops are only written to the log. Nothing is
      sent to AWS." **If it doesn't, stop here.** The scheduler is live.

Open **Provider accounts**, click **Add account**, fill these in, and click **Save**:

| Field | What to enter |
|---|---|
| Name | `Test` |
| AWS account number | The number from step 2 |
| Role ARN | `arn:aws:iam::ACCOUNT:role/instance-scheduler-test`, with the number filled in |
| Regions, with commas between | The test instance's region, such as `eu-west-1` |

Leave the rest as it is. The scheduler asks AWS before it saves. If that doesn't work, it
saves nothing and says why under the button. The table below explains the errors.

- [ ] Within a minute or two, **Last update** has a time and **Last error** is empty.
- [ ] **Instances** lists your test instance as Stopped.
- [ ] Click **Manage**, then **Turn on for 3 hours**. The log says "Dry run: would have
      sent a start to", and the instance is still stopped in the EC2 console.

After you fix something, press **Check** on the account to try again at once.

| Last error says | What to do |
|---|---|
| The app has no AWS credentials of its own | Run only the sign-in command of step 1 again. If that doesn't help, look for "aws_credentials" in the log. `badmatch` or `syntax_error` there means that it can't read a file in `~/.aws`. See the end of step 1 |
| Can't assume ... ExpiredToken | Your sign-in has run out. See below |
| Can't assume ... AccessDenied | Check the role ARN, and repeat the last command of step 2 |
| UnauthorizedOperation | `policy.json` isn't on the role |

## 7. Go live

1. On **Instances**, check that you see only your test instance.
2. Stop the scheduler. In `~/scheduler-test/settings.env`, set `POWER_ACTIONS=live`. Start
   it again as in step 6.
3. Click **Manage**, choose **Until a time** a few minutes from now, and turn it on.

- [ ] The "Dry run" notice is gone.
- [ ] The instance starts, here and in the EC2 console, and stops within a minute or two
      of the time you chose. The scheduler can take about a minute longer to show it.

## When your sign-in runs out

A sign-in lasts up to 12 hours with `aws login`. With SSO, your organization decides. The
scheduler renews its credentials by itself until then. It can go on working for about an
hour more, and longer with SSO. To cut it off sooner, stop it. After that it can't reach
AWS any more, and **Last error** on the Provider accounts page says so.

**While it can't reach AWS, or isn't running, it can't stop anything.** Without AWS, it keeps trying a stop for 15
minutes, then shows an error on the instance and leaves it running. So before you leave it
for the day, check in the EC2 console that the test instance is stopped.

To carry on, sign in again. The scheduler notices within about 7 minutes, without a restart:

```
aws login --remote --profile scheduler-login
```

With SSO, it is `aws sso login --use-device-code --profile scheduler-login`.

Then stop any instance that shows an error, or give it a new stop time.

This is fine for a test. For everyday use, run the scheduler on an EC2 instance with a
role, as in the [live-check guide](live-check.md). Its credentials never run out.

## Tidy up

Stop the scheduler, and terminate the instance in the EC2 console.

If you made a queue, remove it first, with `REGION` and `ACCOUNT` set as before:

```
export AWS_PROFILE=scheduler-login
for RULE in states tags; do
  aws events remove-targets --region "$REGION" --rule "instance-scheduler-${RULE}" --ids queue
  aws events delete-rule --region "$REGION" --name "instance-scheduler-${RULE}"
done
aws sqs delete-queue --region "$REGION" \
  --queue-url "https://sqs.${REGION}.amazonaws.com/${ACCOUNT}/instance-scheduler"
aws iam delete-role-policy --role-name instance-scheduler-test --policy-name read-events
```

Then remove the role, and sign out:

```
export AWS_PROFILE=scheduler-login
aws iam delete-role-policy --role-name instance-scheduler-test --policy-name start-and-stop
aws iam delete-role --role-name instance-scheduler-test
aws logout --profile scheduler-login
```

With SSO, the last one is `aws sso logout`.

Remove `~/scheduler-test`, and the `[instance-scheduler]` part of `~/.aws/credentials`.
