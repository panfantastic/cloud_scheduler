#!/bin/bash
# Runs on a throwaway machine. See run.sh.
set -uo pipefail

ENV=/etc/cloud_scheduler.env
DATA=/var/lib/cloud_scheduler
BACKUPS=/var/backups/cloud_scheduler
CURRENT=/opt/cloud_scheduler/current
OUT=/tmp/out
export HEALTHY_WITHIN=40

ok() { echo "  ok    $1"; }
fail() {
  echo "  FAIL  $1"
  echo "---- the last output"
  tail -n 40 "$OUT"
  exit 1
}
# it "what it should do" command...
it() {
  local what=$1
  shift
  if "$@" >"$OUT" 2>&1 </dev/null; then ok "$what"; else fail "$what"; fi
}
# refuses "what it says" "what it should do" command...
refuses() {
  local says=$1 what=$2
  shift 2
  if "$@" >"$OUT" 2>&1 </dev/null; then fail "$what (it went ahead)"; fi
  grep -q -- "$says" "$OUT" || fail "$what (it didn't say \"$says\")"
  ok "$what"
}
said() { grep -q -- "$1" "$OUT" || fail "It didn't say \"$1\""; }

web() { curl -sS -o /dev/null -w '%{http_code}' "$@"; }
status_is() { [ "$(web "${@:2}")" = "$1" ]; }
visit() { status_is 200 -H "X-Forwarded-Email: $1" http://127.0.0.1:4000/; }
people() { sqlite3 "file:${1:-$DATA/app.db}?mode=ro" "SELECT group_concat(email, ' ') FROM (SELECT email FROM users ORDER BY email)"; }
people_are() { [ "$(people)" = "$1" ] || { echo "People: $(people)"; return 1; }; }
healthy() { [ "$(curl -s http://127.0.0.1:4000/health)" = "ok $1" ]; }
wait_for() { for _ in $(seq 60); do "$@" && return; sleep 1; done; return 1; }
set_to() { sed -i "s|^$1=.*|$1=$2|" "$ENV"; }
here() { make -s -C "$CURRENT" "$@"; }
newest() { find $BACKUPS -name "*-$1" -printf '%f\n' | sort | tail -n 1; }
pid() { systemctl show --property=MainPID --value cloud_scheduler; }

# Erlang writes some texts as numbers.
codes() { printf '%s' "$1" | od -An -tu1 | xargs | tr ' ' ,; }

# A later version, made from this one. Its number is as long, so the compiled files can change
# in place. Each line of its last argument is a change to the database.
later() {
  local to=$1 dir=/home/someone/later-$1 n=0 app lib
  cp -a "$FOLDER" "$dir"
  echo "$to" >"$dir/VERSION"
  mv "$dir/app/lib/cloud_scheduler-$V" "$dir/app/lib/cloud_scheduler-$to"
  mv "$dir/app/releases/$V" "$dir/app/releases/$to"
  app=$dir/app/lib/cloud_scheduler-$to
  find "$dir/app/releases" "$app/ebin/cloud_scheduler.app" -type f -exec sed -i "s/$V/$to/g; s/$(codes "$V")/$(codes "$to")/g" {} +
  # A library can have the same version as this one, and keeps it.
  for lib in "$dir"/app/lib/*-"$V"; do
    [ -d "$lib" ] || continue
    lib=$(basename "$lib" "-$V")
    find "$dir/app/releases" -type f -exec sed -i "s/$lib-$to/$lib-$V/g" {} +
  done
  shift
  for sql in "$@"; do
    n=$((n + 1))
    cat >"$app/priv/repo/migrations/2099010100000${n}_later_$n.exs" <<X
defmodule Later$n do
  use Ecto.Migration
  def change, do: execute("$sql")
end
X
  done
}

cd /home/someone || exit 1
TARBALL=$(ls cloud_scheduler-*.tar.gz)
FOLDER=/home/someone/${TARBALL%.tar.gz}
V=$(echo "$TARBALL" | sed 's/cloud_scheduler-\(.*\)-debian.*/\1/')
# From 1.2.3 they are 2.2.3, 3.2.3 and so on. The last number could become longer.
newer() { echo "$((${V%%.*} + $1)).${V#*.}"; }
V1=$(newer 1)
V2=$(newer 2)
V3=$(newer 3)
V4=$(newer 4)
V5=$(newer 5)
V6=$(newer 6)

if [ "$1" = after-reboot ]; then
  it "starts by itself after a reboot" wait_for healthy "$(cat $CURRENT/VERSION)"
  it "and has its data" people_are "first@example.com second@example.com"
  exit 0
fi

wait_for systemctl is-system-running --quiet || true

it "the checksum is right" sha256sum --check "$TARBALL.sha256"
it "unpacks for an ordinary user" sudo -u someone tar -xzf "$TARBALL"
cd "$FOLDER" || exit 1
if [ "$1" = deb ]; then
  # shellcheck source=install/test/deb.sh
  source /root/deb.sh
  exit 0
fi

it "make alone says what there is" sudo -u someone make -s
said "make upgrade"
refuses "needs root" "install asks for root" sudo -u someone make -s install

echo " Install"
it "installs" make -s install
said "not started yet"
it "the settings are for root only" [ "$(stat -c %a:%U $ENV)" = 600:root ]
it "there is a secret in them" grep -qE '^SECRET_KEY_BASE=.{64}$' $ENV
it "nothing runs yet" bash -c '! systemctl is-active -q cloud_scheduler'
refuses "installed already" "doesn't install twice" make -s install
refuses "PUBLIC_URL must be" "says that an address is needed" make -s start
set_to PUBLIC_URL https://scheduler.example.com
echo "# mine" >>$ENV
it "starts" make -s start
said "dry run"
it "status says so" here status
said "healthy"

echo " Sign-in and protection"
it "nobody gets in without the proxy's header" status_is 401 http://127.0.0.1:4000/
it "someone from the proxy does" visit first@example.com
it "styles are served" bash -c 'curl -sS -H "X-Forwarded-Email: first@example.com" http://127.0.0.1:4000/ | grep -o "/assets/[^\"]*css[^\"]*" | head -1 | xargs -I{} curl -sSf -o /dev/null -H "X-Forwarded-Email: first@example.com" http://127.0.0.1:4000{}'
it "health isn't for those the proxy lets through" status_is 401 -H "X-Forwarded-For: 192.0.2.1" http://127.0.0.1:4000/health
it "it listens on this machine only" bash -c '[ "$(grep -h " 0A " /proc/'"$(pid)"'/net/tcp /proc/'"$(pid)"'/net/tcp6 | awk "{print \$2}" | sort -u)" = 0100007F:0FA0 ]'
it "it isn't root" [ "$(ps -o user:20= -p "$(pid)" | tr -d ' ')" = cloud_scheduler ]
in_service() { nsenter -t "$(pid)" -m setpriv --reuid=cloud_scheduler --regid=cloud_scheduler --clear-groups "$@"; }
it "it can write to its data" in_service touch $DATA/x
rm -f $DATA/x
for place in /opt/cloud_scheduler /etc /var/tmp/.. /var/lib /home; do
  refuses "" "and not to $place" in_service touch "$place/x"
done
nsenter -t "$(pid)" -m bash -c 'touch /opt/x' 2>/dev/null && fail "/opt can be written to in the service"
refuses "Permission denied" "nor read the settings" in_service cat $ENV
refuses "Permission denied" "nor the backups" in_service ls $BACKUPS
it "it has no privileges" [ "$(awk '/^CapBnd/ {print $2}' "/proc/$(pid)/status")" = 0000000000000000 ]

echo " Settings"
set_to POWER_ACTIONS maybe
refuses "POWER_ACTIONS must be" "a mistake is explained" here restart
it "and leaves it running" healthy "$V"
set_to POWER_ACTIONS dry_run
it "check says when they are right" here check
set_to LISTEN_IP 192.0.2.1
refuses "LISTEN_IP must be" "so is an address of another machine" here restart
it "and leaves it running too" healthy "$V"
set_to LISTEN_IP 127.0.0.1
it "restarts" here restart

echo " Metrics"
METRICS=http://127.0.0.1:9568/metrics
it "there are none at first" bash -c "! curl -s $METRICS"
set_to METRICS_PORT 4000
refuses "METRICS_PORT must be" "they need a port of their own" here restart
it "and leaves it running" healthy "$V"
set_to METRICS_PORT 9568
it "restarts with them" here restart
it "they are there" bash -c "curl -sSf $METRICS | grep -qF 'cloud_scheduler_build_info{version=\"$V\"} 1'"
it "check doesn't mind that the port is in use, by the app itself" here check

echo " Backup"
it "makes a backup while it runs" here backup
MANUAL=$(ls $BACKUPS)
it "with the data in it" [ "$(people "$BACKUPS/$MANUAL/app.db")" = first@example.com ]
it "in one file, for root only" [ "$(ls "$BACKUPS/$MANUAL"):$(stat -c %a:%U $BACKUPS "$BACKUPS/$MANUAL/app.db" | paste -sd:)" = app.db:700:root:600:root ]
it "and leaves nothing behind" bash -c "! ls $DATA | grep -v '^app.db'"

echo " A crash"
kill -9 "$(pid)"
it "starts again by itself" wait_for healthy "$V"
it "with its data" people_are first@example.com

echo " Upgrade"
refuses "in use already" "doesn't upgrade to the same version" make -s upgrade
later "$V1"
cd "/home/someone/later-$V1" || exit 1
it "upgrades" make -s upgrade
it "to the new version" healthy "$V1"
it "with its data" people_are first@example.com
it "and its settings" grep -q '^# mine$' $ENV
it "someone else signs in" visit second@example.com
cd "$FOLDER" || exit 1
refuses "is older than" "doesn't upgrade to an older one" make -s upgrade

echo " Rollback, with the same database"
refuses "nobody can answer" "asks first" here rollback
it "goes back" here rollback YES=1
said "nothing that people did since is lost"
it "to the old version" healthy "$V"
it "and nothing is lost" people_are "first@example.com second@example.com"
refuses "no version to go back to" "there is nothing before that" here rollback YES=1

echo " A broken upgrade, which changes the database first"
later "$V2" "CREATE TABLE later (id INTEGER)" "THIS IS NOT SQL"
cd "/home/someone/later-$V2" || exit 1
refuses "is running again, with its database as it was" "goes back by itself" make -s upgrade
said "syntax error"
it "to the old version" healthy "$V"
it "with the old database" bash -c "! sqlite3 'file:$DATA/app.db?mode=ro' .tables | grep -qw later"
it "and nothing is lost" people_are "first@example.com second@example.com"
it "the service file is the old one too" cmp $CURRENT/cloud_scheduler.service /etc/systemd/system/cloud_scheduler.service

echo " An upgrade without room for it"
mount -t tmpfs -o size=1m none $BACKUPS
refuses "isn't enough room" "says so" make -s upgrade
umount $BACKUPS
it "and leaves it running" healthy "$V"

echo " A link that the app's user has put in its folder"
ln -s /etc/shadow $DATA/backup.db
chown -h cloud_scheduler: $DATA/backup.db
it "a backup doesn't follow it" here backup
it "and is the database" people "$BACKUPS/$(newest manual)/app.db"
it "nor changes what it points at" [ "$(stat -c %a:%U /etc/shadow)" != 600:cloud_scheduler ]

echo " An upgrade that is interrupted"
later "$V3" "CREATE TABLE later (id INTEGER)"
cd "/home/someone/later-$V3" || exit 1
setsid bash ./scheduler.sh upgrade >"$OUT" 2>&1 </dev/null &
UPGRADE=$!
wait_for grep -q "^Starting version" "$OUT"
kill -TERM "$UPGRADE"
wait "$UPGRADE" && fail "The upgrade went on"
said "interrupted"
it "goes back" healthy "$V"
it "and nothing is lost" people_are "first@example.com second@example.com"

echo " An upgrade that changes the database, and back"
it "upgrades" make -s upgrade
it "and the database is new" bash -c "sqlite3 'file:$DATA/app.db?mode=ro' .tables | grep -qw later"
it "someone else signs in" visit third@example.com
it "goes back" here rollback YES=1
said "IS LOST"
it "with the database that belongs to it" bash -c "! sqlite3 'file:$DATA/app.db?mode=ro' .tables | grep -qw later"
it "from before the upgrade" people_are "first@example.com second@example.com"
LAST=$(newest before-rollback)
refuses "is newer than" "the newer database is kept, but not for this version" here restore "FROM=$LAST" YES=1
it "and has what came later" [ "$(people "$BACKUPS/$LAST/app.db")" = "first@example.com second@example.com third@example.com" ]

echo " Restore"
refuses "Say which backup" "asks which" here restore YES=1
it "puts one back" here restore "FROM=$MANUAL" YES=1
it "with what it had" people_are first@example.com
LAST=$(newest before-restore)
it "and that can be undone" here restore "FROM=$LAST" YES=1
it "with everything" people_are "first@example.com second@example.com"

echo " Stop"
it "stops" here stop
refuses "NO, so nothing is stopped on time" "status says so, and fails" here status
it "stays off at the next boot" bash -c '! systemctl is-enabled -q cloud_scheduler'
later "$V4"
cd "/home/someone/later-$V4" || exit 1
it "can be upgraded while it is off" make -s upgrade
said "still off"
refuses "NO, so" "and stays off" here status
it "goes back while it is off" here rollback YES=1
said "still off"
it "starts" here start
it "and at the next boot too" systemctl is-enabled -q cloud_scheduler

echo " What is kept"
for next in "$V4" "$V5" "$V6"; do
  [ -d "/home/someone/later-$next" ] || later "$next"
  cd "/home/someone/later-$next" || exit 1
  it "upgrades to $next" make -s upgrade
done
it "keeps 3 versions" [ "$(find /opt/cloud_scheduler/versions -mindepth 1 -printf '%f ' -maxdepth 1 | xargs -n1 | sort | xargs)" = "$V4 $V5 $V6" ]
it "and 5 automatic backups" [ "$(find $BACKUPS -name '*-before-*' | wc -l)" = 5 ]
it "and every other one" [ "$(find $BACKUPS -name '*-manual' | wc -l)" = 2 ]
it "goes back once more" here rollback YES=1
it "to the one before" healthy "$V5"
it "with everything" people_are "first@example.com second@example.com"
