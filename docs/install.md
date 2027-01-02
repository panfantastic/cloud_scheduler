# Install it on a server

This puts the scheduler on a Debian server as a service: one file to copy, and `make` for
everything after that. The file is a `.deb` or a `.tar.gz`, with the same things in it. It is for Debian 12 or 13, on the kind of processor that the release
was built on. Its name says which, such as `amd64`.

The server needs nothing else first. The release has its own Erlang, and the installer adds
the few system packages that it uses. Only the `.tar.gz` needs `make` to be there already.

| Where | What |
|---|---|
| `/etc/cloud_scheduler.env` | The settings. Only root can read them, and nothing ever overwrites them |
| `/var/lib/cloud_scheduler` | The database. The scheduler can write here and nowhere else |
| `/var/backups/cloud_scheduler` | Backups of the database, which only root can read |
| `/opt/cloud_scheduler` | The last few versions, and a link to the one in use |

## 1. Make the release

Let GitHub make it, or make it on your own machine. The file is the same kind either way, and
it is always built inside Debian 12.

### On GitHub

Put the new version in `mix.exs` and at the top of `CHANGELOG.md`, and commit and push that.
Then push a tag with the same version:

```
git tag v0.31.0
git push origin v0.31.0
```

The [Release workflow](../.github/workflows/release.yml) runs every check and test, builds the
release, and installs it on throwaway Debian 12 and 13 machines. If all of that works, there is a
draft on the repository's Releases page, with the `.deb`, the `.tar.gz`, their checksums and what
`CHANGELOG.md` says about it. Look at it, and press **Publish release**. Until then only people
who can write to the repository see it.

To rehearse, open **Actions**, **Release** and **Run workflow**. That does the same without a
draft, and keeps the files with the run for 7 days.

Minutes are free for a public repository, and come out of your plan's for a private one. For a
public repository there is also proof of where the file was made, which you can check with
[GitHub's command line](https://cli.github.com):

```
gh attestation verify cloud-scheduler_0.31.0_amd64.deb --repo <owner>/<repository>
```

### On your own machine

On Debian 12 or later, or Ubuntu 24.04 or later, with `git` and `make`. In a clone of this project, once:

```
make setup
```

It lists what is missing, and asks once before it installs that: system packages, Podman if
there is no Docker that works, the Erlang, Elixir and Node.js that `.tool-versions` lists, the app's
libraries, and the browser that the tests use. Only the system packages need `sudo`. The
languages come with [mise](https://mise.jdx.dev), which it gets too if you don't have it. It
changes nothing in your shell. Run it again after an update of the project.

Then, with everything committed:

```
make release
```

That first says what is missing, if anything is. Then it runs every check and test, builds the
release, and leaves it in `tmp/release` as a `.deb` and a `.tar.gz`, each with a checksum.
`make package` only builds it, and needs nothing but Podman or Docker, and `dpkg-deb` for the
`.deb`. Debian and Ubuntu have that.

To make the `.deb` out of a `.tar.gz` that you have already, on Debian or Ubuntu:

```
make deb FROM=path/to/cloud_scheduler-0.31.0-debian-amd64.tar.gz
```

That takes a few seconds, builds nothing again, and also works for older releases.

### Copy it

Copy the one that you want to the server, with its checksum:

```
scp cloud-scheduler_0.31.0_amd64.deb* you@server:
```

**Use the `.deb`** if other software on the server comes from packages too: `apt` then knows
about it. With the `.tar.gz`, `apt` has nothing to do with it. You can change from the
`.tar.gz` to the `.deb` later, by installing the `.deb` of the same version or a newer one.

## 2. Install it

On the server, with the `.deb`:

```
sha256sum --check cloud-scheduler_0.31.0_amd64.deb.sha256
sudo apt install ./cloud-scheduler_0.31.0_amd64.deb
```

Or with the `.tar.gz`:

```
sudo apt-get install make
sha256sum --check cloud_scheduler-0.31.0-debian-amd64.tar.gz.sha256
tar -xzf cloud_scheduler-0.31.0-debian-amd64.tar.gz
cd cloud_scheduler-0.31.0-debian-amd64
sudo make install
```

It makes a user that nobody can sign in as, the folders, the service and the settings file,
with a secret already in it. It doesn't start anything yet.

## 3. Settings

```
sudo nano /etc/cloud_scheduler.env
```

The file explains each setting. Look at these now:

- `PUBLIC_URL`: the address that people will open, such as `https://scheduler.example.com`.
- `ACCOUNT_ADMIN_EMAILS`: your own email address, so that you can add AWS accounts.
- `MANAGED_TAG_KEY`: the tag that you use in AWS.
- `SLACK_BOT_TOKEN`: from [the Slack guide](slack.md).
- `POWER_ACTIONS`: leave it at `dry_run` until you have looked around.

Then start it:

```
sudo make -C /opt/cloud_scheduler/current start
```

It checks the settings first, and says what is wrong if something is. From then on it also
starts when the server does. After any change to the settings, run the same with `restart`.

## 4. Sign-in and HTTPS

The scheduler has no login of its own. It only listens on this machine, and
[oauth2-proxy](https://oauth2-proxy.github.io/oauth2-proxy/) in front of it signs people in:

```
browser, HTTPS -> nginx -> oauth2-proxy, port 4180 -> scheduler, port 4000
```

Two examples to start from are in `/opt/cloud_scheduler/current`:

- **`oauth2-proxy.cfg`**, for `/etc/oauth2-proxy/oauth2-proxy.cfg`. Fill in your sign-in
  service and who may come in. It has secrets, so let only root and the user that runs
  oauth2-proxy read it: `sudo chown root:oauth2-proxy` and `sudo chmod 640`. Debian has no package for oauth2-proxy. Get version 7.15.6 or
  later from [its releases](https://github.com/oauth2-proxy/oauth2-proxy/releases), which
  also have an example of a systemd service.
- **`nginx.conf`**, for `/etc/nginx/sites-available/cloud_scheduler`. Change the name and the
  certificate, link it in `sites-enabled`, and run `sudo nginx -t`.

**Anyone who can reach port 4000 can say they are anyone.** So keep `LISTEN_IP` at
`127.0.0.1`, and don't let people you don't trust sign in to this server. If nginx and
oauth2-proxy run on another machine, set `LISTEN_IP` to this server's address and
`TRUSTED_PROXIES` to theirs, and let only them reach port 4000.

### When someone's sign-in ends

oauth2-proxy only looks at a request when it arrives, and an open page keeps one connection for
hours. So the page asks again every `SIGN_IN_CHECK_MINUTES`, with a request that goes through
oauth2-proxy. That is every 15 minutes, unless you set it in `/etc/cloud_scheduler.env`. If the
sign-in is still good, nobody notices. If not, the page goes to the sign-in, and what was typed
but not saved is gone.

The server doesn't rely on the page for this. If no answer has come through oauth2-proxy 2
minutes after that time, it ends the connection. Those 2 minutes are for a slow request, and for
a tab in the background, where browsers run timers late.

It works together with these two in `oauth2-proxy.cfg`:

| Setting | In the example | What it does |
|---|---|---|
| `cookie_refresh` | `1h` | After this long, the next request makes oauth2-proxy ask your sign-in service again, if it has a refresh token. **Without this setting it never asks** |
| `cookie_expire` | `12h` | The sign-in ends this long after the last time that the service said yes, or after signing in if `cookie_refresh` isn't set |

- **Someone whose account is switched off** loses access within `cookie_refresh` and
  `SIGN_IN_CHECK_MINUTES` together, and those 2 minutes at most: 1 hour and 17 minutes in the
  example. For that, the
  service has to give refresh tokens and answer `invalid_grant` for a switched-off account.
  Otherwise they keep access until their ID token ends, which the service decides.
- **Someone who signs out of the proxy in another tab**, or whose sign-in has expired, loses
  access at the next check, so within `SIGN_IN_CHECK_MINUTES`, and those 2
  minutes at most.
- An open page counts as use. With `cookie_refresh`, it stays signed in after `cookie_expire`
  too, for as long as the service says yes. To end that after a fixed time, limit how long a
  session or a refresh token lasts in the sign-in service.
- Keep `SIGN_IN_CHECK_MINUTES` shorter than `cookie_refresh`. A quarter of it is a good start.

**If people have to sign in again about every hour**, oauth2-proxy has no refresh token, and the
sign-in ends when the service's ID token does. Many services give one if you add this to
`oauth2-proxy.cfg`, and allow it for this app in the service:

```
scope = "openid email profile offline_access"
```

If you set oauth2-proxy up before version 0.25.0 of the scheduler, also add the two lines about
`cookie_csrf_per_request` from the example. Without them, signing in can fail when several tabs
are open.

## 5. Access to AWS

On EC2, the scheduler uses the role that is attached to the server. The
[live check](live-check.md)
has the policies, and a list to go through before you change `POWER_ACTIONS` to `live`.

## Every day

Each of these works from any folder, with `sudo make -C /opt/cloud_scheduler/current` in
place of `sudo make`.

| Command | |
|---|---|
| `sudo make status` | What is running, and whether it is healthy. It fails if it isn't, so a monitor can use it |
| `sudo make logs` | Follows the log |
| `sudo make restart` | After a change to the settings. It checks them first, and most mistakes leave it running as it was |
| `sudo make stop` | Off, also after the server starts again. **While it is off, nothing is stopped on time** |
| `sudo make backup` | Copies the database, while the scheduler keeps running |
| `sudo make backups` | Lists the backups |
| `sudo make restore FROM=<name>` | Puts a backup back. It asks first, and backs up what is there now |

A backup on the same server doesn't help if the server is lost, so copy them somewhere else
too. The settings file isn't in them.

For a backup every night, put this in `/etc/cron.d/cloud_scheduler`. They stay until you
remove them:

```
30 3 * * * root make -s -C /opt/cloud_scheduler/current backup >/dev/null
```

A program on the server can also ask `http://127.0.0.1:4000/health`. It answers `ok` and the
version, and only to the server itself.

## Metrics

The scheduler can give totals to Prometheus, or to anything that reads its format, such as
[Grafana Alloy](https://grafana.com/docs/alloy/latest/). They are off until you choose a port
in `/etc/cloud_scheduler.env`:

```
METRICS_PORT=9568
```

If your settings file is from before version 0.21.0, add that line yourself. Then
`sudo make restart`, and look at them on the server:

```
curl http://127.0.0.1:9568/metrics
```

Two examples are in `/opt/cloud_scheduler/current`:

- **`metrics.alloy`** has what to add to `/etc/alloy/config.alloy`. Change the address that it
  sends to, or use the `prometheus.remote_write` that you have already.
- **`alerts.yml`** has alerts for Prometheus or Mimir.

**Nobody signs in to read the metrics.** They have no instances and no people in them, but they
do have the names and IDs of your AWS accounts. Only this server can read them unless you
change it. If Alloy runs on another machine, set `METRICS_LISTEN_IP` to this server's address
and let only that machine reach the port. It isn't encrypted.

These are the ones to watch. Every name starts with `cloud_scheduler_`:

| Metric | |
|---|---|
| `instances_stop_failed` | Instances that are still on because the scheduler gave up on stopping them. It should be 0 |
| `instances_stop_overdue` | Instances that are still on over a minute after their stop was due or asked for, while the scheduler is still trying. It should be 0 |
| `region_last_heard_timestamp_seconds` | When AWS last told it about a region. `time()` minus this is normally below the time in Settings for asking AWS after hearing nothing, which is 7 minutes |
| `region_error`, `queue_error` | 1 while a region, or its event queue, can't be read |
| `instances` | How many instances there are, by `state`. Also `instances_locked` and `instances_kept_on` |
| `actions_total` | Starts and stops that are over, by `action` and `outcome` |
| `action_delay_seconds` | How long after it was due AWS accepted a start or stop |
| `aws_requests_total`, `queue_reads_total` | Requests to AWS, by `outcome` |
| `events_total`, `event_delay_seconds` | Events from AWS, and how long they took to arrive |
| `slack_messages_total` | Messages to a channel or a person, by `outcome` |
| `http_request_duration_seconds`, `live_event_duration_seconds`, `database_query_duration_seconds` | How long pages, clicks and the database take |
| `build_info`, `power_actions_live`, `start_time_seconds`, `memory_bytes`, `database_bytes` | The scheduler itself. `power_actions_live` is 0 in a dry run |

Those that end in `_total` count from when the scheduler started, so use `increase()` or
`rate()`. An account that is switched off has no instances or regions there.

## Upgrade

Copy the new release to the server. With the `.deb`:

```
sudo apt install ./cloud-scheduler_0.31.0_amd64.deb
```

With the `.tar.gz`, unpack it as in part 2. Then, in its folder:

```
sudo make upgrade
```

Either of them checks that the new version works on this server with your settings, while the
old one still runs. Then it stops the scheduler, backs up the database, changes to the new
version and waits until it is healthy. That usually takes less than a minute. A stop that was
due meanwhile happens straight after.

**If the new version doesn't work, it goes back by itself**, with the database as it was, and
shows the end of the log. The same happens if you press Ctrl and C or lose the connection.

After a power failure in the middle of it, the next `make` command that changes something sees
to it: it keeps the new version if that works, and goes back if it doesn't. With the `.deb`,
`sudo dpkg --configure cloud-scheduler` does.

If an upgrade fails with the `.deb`, `apt` says that the package isn't configured, and **tries
again each time that it installs something**. If the new version fails again, the scheduler is
off for up to a few minutes each time. So don't leave it like that. Either put right what is
wrong and run `sudo dpkg --configure cloud-scheduler`, or install the `.deb` of the version that
is running again, with `sudo apt install --allow-downgrades ./<file>`.

## Go back

If you find out later that you'd rather have the old version:

```
sudo make -C /opt/cloud_scheduler/current rollback
```

This is also the way with the `.deb`. `apt` can't go back to an older version by itself, because
it knows nothing about the database, so the package refuses that. After the rollback `apt` still
lists the newer version. That does no harm. To make it right, install the older `.deb` after
the rollback, with `--allow-downgrades`.


- If both versions use the same database, nothing is lost.
- If the new one changed the database, the old one can't use it. Then the backup from just
  before the upgrade goes back too, and **what people did since is lost**. It says so and
  asks first.

The last 3 versions stay on the server, and the last 5 backups that these commands made by
themselves. A scheduler that was off stays off, whichever of them you run.

## Remove it

With the `.deb`:

```
sudo apt remove cloud-scheduler
```

That turns it off and takes away every version of the app. The settings, the database and the
backups stay, for when you install the same version or a newer one again. An older one is
refused, because it can't use that database.
`sudo apt purge cloud-scheduler` also deletes the settings. **Neither deletes the database or
its backups.** They are the second and third place in the table at the top, and only you can
delete them.

With the `.tar.gz`:

```
sudo make -C /opt/cloud_scheduler/current stop
sudo rm /etc/systemd/system/cloud_scheduler.service
sudo systemctl daemon-reload
```

Then delete the four places in the table at the top, if you don't need them any more. The
second and third have your data.
