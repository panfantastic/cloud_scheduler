# Instance scheduler

A small web app that turns cloud instances on when people need them and off when they
don't, so that nobody pays for machines that run all night by accident. It works with
Amazon EC2, across several AWS accounts.

![The list of instances, with the panel that manages one](docs/instances.png)

- **Every start gets a stop time**, 3 hours later unless you choose something else. You can
  also keep an instance on with no stop time.
- **Schedules** turn an instance on once, or again and again at set times.
- **Slack tells your channels 15 minutes before a stop**, with a link to add time. Whoever has
  locked the instance or subscribed to it also gets a direct message, at a time they choose.
- **Anyone can lock an instance while it is on**, so that only they or an admin can
  stop it. The lock ends when the instance stops, unless they untick that.
- **Anyone can subscribe to an instance**, to get a direct message before it stops without
  keeping anyone else out.
- **An EC2 tag decides what it may touch.** It never starts or stops an instance without
  the tag, even one that is already running.
- **It starts in a dry run**, which only logs what it would do.
- **A small "i" explains** whatever needs it, in a few steps, some with a moving picture.
- **The pages stay calm.** Nothing moves by itself, and turning on, extending and stopping
  each take two deliberate steps. That helps people with dyslexia, and anyone in a hurry.
- **A JSON API** can do what the pages do, except manage provider accounts and settings.

It is written in Elixir, with Phoenix LiveView, Ash and SQLite. It has no login of its own:
it sits behind [oauth2-proxy](https://oauth2-proxy.github.io/oauth2-proxy/), or is open to
networks that you choose.

**Status:** new. It has a full set of tests, but they use a made-up AWS and Slack. It
hasn't been used on a real AWS account yet, so follow the live check below before you
trust it with anything that matters.

- [Install it on a server](docs/install.md), with `make`, and upgrade it
- [Set up Slack](docs/slack.md), for warnings before a stop
- [Run it with a test AWS account](docs/test-account.md), the quickest way to see it work
  with real instances
- [Live check](docs/live-check.md), to try it on real AWS, starting in a dry run
- [`SPEC.md`](SPEC.md), what it does in every case, and why

## Try it

You don't need AWS or Slack for this. It runs on made-up instances.

On Debian 12 or later, or Ubuntu 24.04 or later, with `git` and `make`:

```
make setup
bin/with-languages mix phx.server
```

`make setup` says what is missing, and asks before it installs that: the system packages in
[`requirements.yml`](requirements.yml), the Erlang, Elixir and Node.js in `.tool-versions`, the
libraries, a database, and the browser for the tests. `bin/with-languages` finds those
languages. You don't need it if `mix` is already the right one, or if you
[activate mise](https://mise.jdx.dev/getting-started.html) in your shell.

On another system, install those languages and packages yourself, and run `mix setup`.

Open <http://localhost:4000>. You are signed in as `dev@localhost`. To be someone
else, set `DEV_USER_EMAIL`. Set it to an empty value to see what a request without an
email gets.

To use it from another computer, put these two lines in a file named `local.env`,
which git ignores, and start the server again:

```
LISTEN_IP=0.0.0.0
API_LOCAL_ADDR_RANGES=192.0.2.0/24
```

`API_LOCAL_ADDR_RANGES` is the network you connect from, or several with commas between. Then
open `http://<the machine's IP address>:4000`. If you are refused, the page and the
log say which address the app saw. Other variables from the table below work there too.

Development runs on a made-up cloud (`dev/demo.ex`) and never touches AWS
or Slack. Warnings show in the log.

`mix check` runs every check and test.

## Production settings

`make release` packs a release for a Debian server, as a `.deb` and a `.tar.gz`, and the
[install guide](docs/install.md) says how to use it. Its settings are in
`/etc/cloud_scheduler.env`. The installer takes care of `DATABASE_PATH`, `PHX_SERVER` and
`SECRET_KEY_BASE`.

| Variable | |
|---|---|
| `DATABASE_PATH` | Required. The SQLite file |
| `PUBLIC_URL` | Required. The address people open |
| `PHX_SERVER` | Set `true`, or a release answers no requests |
| `SECRET_KEY_BASE` | Required. Make one with `mix phx.gen.secret` |
| `AUTH_EMAIL_HEADER` | Default `x-forwarded-email`. Must start with `x-` |
| `LISTEN_IP` | Default `127.0.0.1`, so only this machine can connect. `0.0.0.0` means every IPv4 address, and `::` every address |
| `TRUSTED_PROXIES` | Default `127.0.0.1,::1`. The address of oauth2-proxy. The email header only counts from there |
| `SIGN_IN_CHECK_MINUTES` | Default 15. How often an open page asks oauth2-proxy whether the person is still signed in. [How it lines up with `cookie_refresh`](docs/install.md#when-someones-sign-in-ends) |
| `API_LOCAL_ADDR_RANGES` | Networks that can connect straight to the app as admins, with commas between. None by default |
| `TEST_USERS` | Only for [a test copy](docs/test-account.md#try-it-as-several-people). Email addresses, with commas between, that people in `API_LOCAL_ADDR_RANGES` can act as. While it is set, nobody can sign in through oauth2-proxy |
| `PORT` | Default 4000 |
| `METRICS_PORT` | None by default. Set one, such as 9568, for [totals that Prometheus or Grafana Alloy can read](docs/install.md#metrics) at `/metrics` there |
| `METRICS_LISTEN_IP` | Default `127.0.0.1`. Nobody signs in to read the metrics, so think before you change it |
| `MANAGED_TAG_KEY` | Default `InstanceScheduler`. Must match the tag exactly |
| `MANAGED_TAG_VALUES` | Default `true,t,yes,y,on,1`. Case doesn't matter. With any other value, or none, the app leaves the instance alone |
| `EVENT_QUEUE_ARNS` | Only for [one central queue](docs/live-check.md#one-queue-for-every-account). The ARNs of SQS queues, with commas between. An account's own queue is set on the Provider accounts page |
| `QUIET_POLL_MINUTES` * | Default 7. How long to hear nothing from a region before asking AWS |
| `FULL_POLL_MINUTES` * | Default 60. How often to ask AWS even so |
| `EVENT_LOG_DAYS` * | Default 30. How many days to keep the events in each account's log |
| `RUN_HISTORY_DAYS` * | Default 30. How many days to keep a run in its instance's history after it ends |
| `POWER_ACTIONS` | Default `dry_run`, which only logs what would be started and stopped. Set `live` to really do it |
| `ACCOUNT_ADMIN_EMAILS` | Who can see and edit accounts and settings, with commas between. None means nobody |
| `DEFAULT_RUN_MINUTES` * | Default 180 |
| `SLACK_BOT_TOKEN` | For warnings before a stop. None means no warnings. See [Set up Slack](docs/slack.md) |
| `WARN_MINUTES` * | Default 15. How long before a stop to tell the channels. People can choose another time for their own messages |
| `DEFAULT_TIMEZONE` * | Default `Europe/London`. The fallback time zone. A new schedule starts out with the local time of its instance's AWS region, and with this one only if the app doesn't know that region. Messages on Slack do the same |
| `MINUTES_FOR_TESTING` | Default `false`. `true` offers minutes in place of hours in the Manage panel, for short tests |
| `ACTION_FIRST_WAIT_MINUTES` * | Default 2. How long after a start or stop to try it again. The wait then doubles |
| `ACTION_GIVE_UP_MINUTES` * | Default 15 |

Those marked * can also be changed on the app's Settings page, by the people in
`ACCOUNT_ADMIN_EMAILS`. Once one has been saved there, the variable no longer counts.

AWS credentials come from the role of the EC2 instance the app runs on. Elsewhere, they
can come from [your own sign-in](docs/test-account.md#1-sign-in-to-aws). Accounts are
added in the app, by the people in `ACCOUNT_ADMIN_EMAILS`.

Everyone in an `API_LOCAL_ADDR_RANGES` network has full control without signing in, accounts
included, so keep the networks small. The app speaks plain HTTP, so use this only where
nobody can listen in. A port forward, such as Docker's or an Incus proxy device, can make
every connection seem to come from one address, often `127.0.0.1`. Then everyone looks
like that address, and the email header can be forged. Don't put one in front of the app.

## Licence

[MIT](LICENSE).
