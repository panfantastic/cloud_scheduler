#!/bin/bash
# What the Makefile next to it does. Each version has its own copy of both.
#
#   /opt/cloud_scheduler/versions/<version>   what each release contained
#   /opt/cloud_scheduler/current              a link to the one in use
#   /etc/cloud_scheduler.env                  the settings, which are never overwritten
#   /var/lib/cloud_scheduler                  the database
#   /var/backups/cloud_scheduler              backups of it, which only root can read
set -euo pipefail
umask 022
cd "$(dirname "$(readlink -f "$0")")"

NAME=cloud_scheduler
ROOT=/opt/$NAME
SETTINGS=/etc/$NAME.env
DATA=/var/lib/$NAME
BACKUPS=/var/backups/$NAME
UNIT=/etc/systemd/system/$NAME.service
HERE=$PWD
# How to run this again: from the folder of a release that someone unpacked, or from anywhere.
case "$HERE" in
  "$ROOT"/* | /usr/lib/cloud-scheduler) AGAIN="sudo make -C $ROOT/current" ;;
  *) AGAIN="sudo make" ;;
esac
KEEP_VERSIONS=3
KEEP_BACKUPS=5
# Seconds. A new version can have a large database to change first.
HEALTHY_WITHIN=${HEALTHY_WITHIN:-120}

say() { printf '%s\n' "$@"; }
warn() { say "$@" >&2; }
die() {
  warn "" "$@"
  exit 1
}

## Looking

version_here() { cat "$HERE/VERSION"; }
current() { basename "$(readlink "$ROOT/current" 2>/dev/null || true)"; }
installed() { [ -L "$ROOT/current" ] && [ -d "$ROOT/current/app" ]; }
# Also while systemd is about to start it again after a crash.
is_on() {
  case "$(systemctl is-active "$NAME")" in
    active | activating | reloading | deactivating) return 0 ;;
    *) return 1 ;;
  esac
}

# A setting's value, or the default. The last one counts, as it does for systemd.
setting() {
  local value
  value=$(sed -n "s/^[[:space:]]*$1=//p" "$SETTINGS" | tail -n 1 |
    sed -e 's/[[:space:]]*$//' -e 's/^"\(.*\)"$/\1/' -e "s/^'\(.*\)'\$/\1/")
  printf '%s' "${value:-$2}"
}

health_url() {
  local ip
  ip=$(setting LISTEN_IP 127.0.0.1)
  case "$ip" in
    0.0.0.0) ip=127.0.0.1 ;;
    ::) ip="[::1]" ;;
    *:*) ip="[$ip]" ;;
  esac
  printf 'http://%s:%s/health' "$ip" "$(setting PORT 4000)"
}

# "ok <version>", or what is wrong, or nothing if it doesn't answer.
health() { curl --silent --noproxy '*' --max-time 5 "$(health_url)" 2>/dev/null || true; }

need_root() {
  [ "$(id -u)" = 0 ] || die "This needs root. Run it again with sudo in front: $AGAIN $1"
}

# Two at once could mix up two versions.
only_one() {
  exec 9>"/run/lock/$NAME.lock"
  flock --nonblock 9 ||
    die "Another make command for the scheduler is still running. Wait for it to finish."
}

need_installed() {
  installed || die "The scheduler isn't installed yet. Run: sudo make install"
}

confirm() {
  local answer=""
  if [ "${YES:-}" = 1 ]; then return; fi
  [ -t 0 ] ||
    die "This asks a question first, and nobody can answer it here. To go ahead anyway, add YES=1"
  read -r -p "$1 Type yes to go ahead: " answer
  [ "$answer" = yes ] || die "Nothing was changed."
}

## Running a little of the app's own code, as its own user and with its settings

run_app() {
  local version=$1 code=$2
  systemd-run --quiet --pipe --wait --collect \
    --property=User="$NAME" --property=Group="$NAME" \
    --property=EnvironmentFile="$SETTINGS" \
    --property=RuntimeDirectory="${NAME}_tool" --property=RuntimeDirectoryMode=0700 \
    --property=UMask=0077 --property=NoNewPrivileges=true \
    --setenv=PHX_SERVER=true --setenv=DATABASE_PATH="$DATA/app.db" \
    --setenv=HOME="$DATA" --setenv=LANG=C.UTF-8 --setenv=RELEASE_DISTRIBUTION=none \
    --setenv=RELEASE_TMP="/run/${NAME}_tool" --setenv=ERL_CRASH_DUMP_SECONDS=0 \
    "$ROOT/versions/$version/app/bin/$NAME" eval "$code" </dev/null
}

check_settings() {
  [ "$(setting DATABASE_PATH "$DATA/app.db")" = "$DATA/app.db" ] ||
    die "Take DATABASE_PATH out of $SETTINGS. The database is always $DATA/app.db," \
      "so that backups and upgrades find it."
  run_app "$1" "CloudScheduler.Release.check!()" ||
    die "Something is wrong with the settings, and the lines above say what." \
      "Change them with: sudo nano $SETTINGS"
}

## Files

check_machine() {
  local arch package missing=()
  arch=$(dpkg --print-architecture 2>/dev/null || true)
  [ "$arch" = "$(cat "$HERE/ARCH")" ] ||
    die "This release is for Debian on $(cat "$HERE/ARCH"), and this machine is ${arch:-not Debian}."
  [ -d /run/systemd/system ] || die "This needs a machine that runs systemd."

  while read -r package; do
    # The last two are there too, while apt is still busy with others.
    dpkg-query --show --showformat='${db:Status-Status}' "$package" 2>/dev/null |
      grep -qxE 'installed|triggers-(pending|awaited)' || missing+=("$package")
  done <"$HERE/PACKAGES"

  if [ ${#missing[@]} -gt 0 ]; then
    say "Installing these system packages: ${missing[*]}"
    apt-get update --quiet=2 || true
    DEBIAN_FRONTEND=noninteractive apt-get install --yes --quiet=2 --no-install-recommends \
      "${missing[@]}" >/dev/null || die "Those packages couldn't be installed."
  fi
}

# Puts this release next to the others. The app can read it and not change it.
copy_release() {
  local version=$1
  [ "$HERE" != "$ROOT/versions/$version" ] || return 0
  install -d -m 755 "$ROOT" "$ROOT/versions"
  rm -rf "${ROOT:?}/versions/${version:?}.new"
  cp -R "$HERE" "$ROOT/versions/$version.new"
  chown -R root:root "$ROOT/versions/$version.new"
  chmod -R u=rwX,go=rX "$ROOT/versions/$version.new"
  rm -rf "${ROOT:?}/versions/${version:?}"
  mv "$ROOT/versions/$version.new" "$ROOT/versions/$version"
}

# Makes a version the one in use, with its own service file.
use_version() {
  ln -sfn "versions/$1" "$ROOT/current.new"
  mv -T "$ROOT/current.new" "$ROOT/current"
  install -m 644 "$ROOT/versions/$1/$NAME.service" "$UNIT"
  systemctl daemon-reload
  touch "$ROOT/versions/$1"
}

migrations() {
  find "$ROOT/versions/$1/app/lib" -path "*/$NAME-*/priv/repo/migrations/*.exs" -printf '%f\n' | sort
}

# The backup from just before the version in use was installed, which a rollback needs.
rollback_backup() {
  find "$BACKUPS" -mindepth 1 -maxdepth 1 -type d -name "*-before-$(current)" -printf '%f\n' |
    sort -r | head -n 1
}

# Keeps the versions that were used last and the last backups that were made by themselves,
# and always what a rollback needs. Backups that someone asked for stay.
prune() {
  local name kept=0 needed
  needed=$(rollback_backup)
  while read -r name; do
    case "$name" in
      *.new) ;; # A copy that was interrupted
      "$(current)" | "$(backup_version "$needed")")
        kept=$((kept + 1))
        continue
        ;;
      *)
        kept=$((kept + 1))
        [ "$kept" -gt "$KEEP_VERSIONS" ] || continue
        ;;
    esac
    rm -rf "${ROOT:?}/versions/${name:?}"
  done < <(find "$ROOT/versions" -mindepth 1 -maxdepth 1 -type d -printf '%T@ %f\n' |
    sort -rn | cut -d' ' -f2)

  while read -r name; do
    [ "$name" != "$needed" ] || continue
    rm -rf "${BACKUPS:?}/${name:?}"
  done < <(find "$BACKUPS" -mindepth 1 -maxdepth 1 -type d -name '*-before-*' -printf '%f\n' |
    sort -r | tail -n "+$((KEEP_BACKUPS + 1))")
}

## The database: app.db, app.db-wal and app.db-shm, which belong together

# Its time, its version and what it was for, such as 20270131T180500Z-0.19.0-manual
backup_name() { printf '%s-%s-%s' "$(date -u +%Y%m%dT%H%M%SZ)" "$1" "$2"; }
backup_version() { printf '%s' "$1" | sed -E 's/^[0-9TZ]+-(.*)-(manual|before-.*)$/\1/'; }

new_backup() {
  install -d -m 700 "$BACKUPS"
  [ ! -e "$BACKUPS/$1" ] || die "There is a backup from this second already. Try again."
  # What is left of one that was interrupted
  find "$BACKUPS" -mindepth 1 -maxdepth 1 -type d -name '*.new' -exec rm -rf {} +
  mkdir -m 700 "$BACKUPS/$1.new"
}

# Root never opens or writes a file in the data folder itself. The app's user owns it, and
# could have put a link to something else there.
as_app() { setpriv --reuid="$NAME" --regid="$NAME" --clear-groups "$@"; }

# Copies a file out of the data folder, and makes sure that all of it has arrived.
copy_out() {
  as_app cat "$1" >"$2" && as_app cat "$1" | cmp --silent - "$2" && chmod 600 "$2"
}

# Room for a backup, for another copy of the database, and for this many KB more.
check_space() {
  local needed free place
  needed=$(($(du -sk "$DATA" | cut -f1) * 2 + ${1:-0} + 20480))
  install -d -m 700 "$BACKUPS"
  for place in "$BACKUPS" "$DATA" "$ROOT"; do
    free=$(df --output=avail -k "$place" | tail -n 1)
    [ "$free" -gt "$needed" ] ||
      die "There isn't enough room in $place. This needs $((needed / 1024)) MB, and $((free / 1024)) MB is free."
  done
}

# While the app is off, its files are the whole database.
backup_stopped() {
  local file
  new_backup "$1"
  for file in app.db app.db-wal app.db-shm; do
    if [ -e "$DATA/$file" ]; then
      copy_out "$DATA/$file" "$BACKUPS/$1.new/$file" || return 1
    fi
  done
  sync
  mv "$BACKUPS/$1.new" "$BACKUPS/$1"
}

# While it is on, copying its files could catch them halfway through a change. So its own
# code asks the database for a copy.
backup_running() {
  local copy=$DATA/backup.db
  new_backup "$1"
  rm -f "${DATA:?}/backup.db"
  if ! run_app "$(current)" "CloudScheduler.Release.backup!(\"$copy\")" ||
    ! copy_out "$copy" "$BACKUPS/$1.new/app.db"; then
    rm -f "${DATA:?}/backup.db"
    rm -rf "${BACKUPS:?}/${1:?}.new"
    die "The backup wasn't made. The lines above say why."
  fi
  rm -f "${DATA:?}/backup.db"
  sync
  mv "$BACKUPS/$1.new" "$BACKUPS/$1"
}

# Only while the app is off. The database that is there stays until all of the other one has
# arrived. None of its files may stay behind then. The app makes app.db-shm again.
put_back() {
  local file
  [ -f "$BACKUPS/$1/app.db" ] || return 1
  rm -f "${DATA:?}/new.db" "${DATA:?}/new.db-wal"
  for file in "" -wal; do
    [ -e "$BACKUPS/$1/app.db$file" ] || continue
    # shellcheck disable=SC2016
    as_app sh -c 'umask 077 && cat >"$1"' sh "$DATA/new.db$file" <"$BACKUPS/$1/app.db$file" &&
      as_app cat "$DATA/new.db$file" | cmp --silent - "$BACKUPS/$1/app.db$file" || return 1
  done
  sync
  rm -f "${DATA:?}/app.db-wal" "${DATA:?}/app.db-shm" || return 1
  mv -f "$DATA/new.db" "$DATA/app.db" || return 1
  if [ -e "$DATA/new.db-wal" ]; then mv -f "$DATA/new.db-wal" "$DATA/app.db-wal" || return 1; fi
  sync
}

## Starting and changing

restarts() { systemctl show --property=NRestarts --value "$NAME"; }

# Whether the version in use answers in time, and still does a little later.
wait_until_healthy() {
  local wanted before deadline=$((SECONDS + HEALTHY_WITHIN))
  wanted="ok $(current)"
  before=$(restarts)
  while [ "$SECONDS" -lt "$deadline" ]; do
    if [ "$(health)" = "$wanted" ]; then
      sleep 3
      if [ "$(health)" = "$wanted" ]; then return 0; fi
    fi
    # It keeps crashing, so waiting won't help.
    [ $(($(restarts) - before)) -lt 3 ] || return 1
    sleep 1
  done
  return 1
}

start_and_wait() {
  systemctl start "$NAME" && wait_until_healthy
}

show_log() {
  warn "" "The last lines of its log:"
  journalctl --unit "$NAME" --since "$1" --no-pager --output cat |
    tail -n 40 >&2 || true
}

now() { date '+%Y-%m-%d %H:%M:%S'; }

power() {
  if [ "$(setting POWER_ACTIONS dry_run)" = live ]; then
    say "live: it really starts and stops instances"
  else
    say "in a dry run: it only logs what it would start and stop"
  fi
}

# What a change of version needs to go on after a power failure: "before" or "after" the first
# thing that can't be left halfway, the version there was, whether it was on, and the backup.
CHANGING=$ROOT/changing
note() {
  printf '%s %s %s %s\n' "$1" "$OLD" "${WAS_ON:-0}" "${SAVED:--}" >"$CHANGING.new"
  mv "$CHANGING.new" "$CHANGING"
  sync "$ROOT"
}

# After a change that was cut off so suddenly that it couldn't go back itself.
recover() {
  local when
  [ -e "$CHANGING" ] || return 0
  read -r when OLD WAS_ON SAVED <"$CHANGING"
  [ "$WAS_ON" != 0 ] || WAS_ON=""
  [ "$SAVED" != - ] || SAVED=""
  SINCE=$(now)
  say "The last change of version or database was cut off. Looking at how it is now."
  if [ "$when" = before ]; then
    if [ -n "$WAS_ON" ] && ! is_on; then systemctl start "$NAME"; fi
  elif { [ -z "$WAS_ON" ] && ! is_on; } || ! start_and_wait; then
    # It may have worked for a while since then, so nothing of that is thrown away.
    systemctl stop "$NAME"
    backup_stopped "$(backup_name "$(current)" before-recovery)" ||
      die "The database couldn't be backed up, so nothing was changed. The scheduler is off."
    go_back "Version $(current) wasn't in place yet, or doesn't work."
  fi
  rm -f "$CHANGING"
  say "Version $(current) is all there."
}

# Changes to a version, and back again if that doesn't work or this is interrupted. If the
# scheduler was off, it stays off.
#   change_to <version> <a name for the backup it makes first> [<the backup to put back>]
change_to() {
  OLD=$(current)
  WAS_ON=""
  SAVED=""
  SINCE=$(now)
  if is_on; then WAS_ON=1; fi
  trap 'go_back "This was interrupted."' INT TERM HUP
  trap 'go_back "Something went wrong."' EXIT

  note before
  if [ -n "$WAS_ON" ]; then
    say "Stopping the scheduler."
    systemctl stop "$NAME"
  fi
  # There is none before the first start.
  if [ -e "$DATA/app.db" ]; then
    say "Backing up the database to $BACKUPS/$2"
    backup_stopped "$2" || go_back "The database couldn't be backed up."
    SAVED=$2
  fi
  note after
  if [ -n "${3:-}" ]; then
    say "Putting back the database from $BACKUPS/$3"
    put_back "$3" || go_back "The database couldn't be put back."
  fi
  touch "$ROOT/versions/$OLD"
  use_version "$1"
  if [ -n "$WAS_ON" ]; then
    say "Starting version $1. This can take a minute."
    if ! start_and_wait; then
      show_log "$SINCE"
      go_back "Version $1 didn't start properly."
    fi
  fi
  trap - EXIT INT TERM HUP
  rm -f "$CHANGING"
  prune
}

# Also when a terminal has gone, so nothing here may stop it.
go_back() {
  trap - EXIT
  trap "" INT TERM HUP PIPE
  set +e
  warn "" "$1 Going back to how it was, with version $OLD."
  systemctl stop "$NAME"
  use_version "$OLD"
  # If there is no backup yet, the database hasn't been touched.
  if [ -n "$SAVED" ] && ! put_back "$SAVED"; then
    rm -f "$CHANGING"
    die "THE SCHEDULER IS OFF, so nothing is stopped on time. Its database couldn't be put back." \
      "Look at whether the disk is full. The database is safe in $BACKUPS/$SAVED" \
      "Then run: sudo make -C $ROOT/current restore FROM=$SAVED" \
      "and: sudo make -C $ROOT/current start"
  fi
  rm -f "$CHANGING"
  if [ -z "$WAS_ON" ]; then
    die "Everything is as it was. The scheduler is off, as it was before."
  elif start_and_wait; then
    die "Version $OLD is running again, with its database as it was."
  else
    show_log "$SINCE"
    die "Version $OLD DOESN'T WORK EITHER, so nothing is stopped on time. It keeps trying to start." \
      "The lines above say why. Its database is as it was."
  fi
}

# How it is after a change of version or database.
result() {
  if [ -n "$WAS_ON" ]; then
    say "" "$1 is running. It is $(power)."
  else
    say "" "$1 is in place. The scheduler is still off, as it was. To start it: $AGAIN start"
  fi
}

## The commands

cmd_help() {
  cat <<END
The instance scheduler, version $(version_here)

  sudo make install     the first time: makes its user, folders, settings and service
  sudo make upgrade     in the folder of a new release: backs up, changes to it, and goes
                        back by itself if it doesn't work
  sudo make rollback    goes back to the version before the last upgrade

  sudo make start       starts it, now and whenever the machine starts
  sudo make stop        stops it until the next start
  sudo make restart     uses changed settings
  sudo make check       says whether the settings are right, and changes nothing

  sudo make status      what is running, and whether it is healthy
  sudo make logs        follows the log. Press Ctrl and C to leave it

  sudo make backup      copies the database, while the scheduler keeps running
  sudo make backups     lists the backups
  sudo make restore FROM=<name>   puts one back

Settings  $SETTINGS
Database  $DATA
Backups   $BACKUPS

After installing, all of them work from any folder: sudo make -C $ROOT/current status
END
}

cmd_install() {
  local version
  version=$(version_here)
  if installed; then
    die "Version $(current) is installed already. To change to $version, run: $AGAIN upgrade"
  fi
  if [ -e "$ROOT" ] && [ ! -d "$ROOT/versions" ]; then
    die "There is something else in $ROOT, which this didn't install. If it is an older copy of" \
      "the scheduler, stop it and move that folder away first. Its settings and database can stay."
  fi

  check_machine
  if ! id "$NAME" >/dev/null 2>&1; then
    say "Making the user $NAME, which nobody can sign in as."
    useradd --system --user-group --home-dir "$DATA" --no-create-home \
      --shell /usr/sbin/nologin "$NAME"
  fi
  install -d -m 700 -o "$NAME" -g "$NAME" "$DATA"
  # An older copy can have had another user.
  chown -hR "$NAME:$NAME" "$DATA"
  install -d -m 700 "$BACKUPS"

  if [ -e "$SETTINGS" ]; then
    say "Keeping the settings in $SETTINGS"
  else
    # Through a pipe, because everyone can see the words of a command.
    (umask 077 && printf 's|^SECRET_KEY_BASE=.*|SECRET_KEY_BASE=%s|' \
      "$(openssl rand -base64 48 | tr -d '\n')" |
      sed --file=/dev/stdin "$HERE/settings.example.env" >"$SETTINGS.new")
    mv "$SETTINGS.new" "$SETTINGS"
    say "Made the settings file, $SETTINGS"
  fi
  chown root:root "$SETTINGS"
  chmod 600 "$SETTINGS"

  say "Copying version $version to $ROOT"
  copy_release "$version"
  use_version "$version"
  cat <<END

Version $version is installed, and not started yet.

1. Fill in the settings. At least PUBLIC_URL is needed:
     sudo nano $SETTINGS
2. Start it:
     $AGAIN start

Examples for nginx and oauth2-proxy are in $ROOT/current
END
}

running() {
  say "Version $(current) is running, and starts by itself when the machine does." \
    "It is $(power)." "Open $(setting PUBLIC_URL "")"
}

cmd_start() {
  local since
  need_installed
  if is_on; then
    systemctl enable --quiet "$NAME"
    die "It is on already. To use changed settings, run: $AGAIN restart"
  fi
  check_settings "$(current)"
  since=$(now)
  say "Starting. This can take a minute."
  systemctl enable --quiet "$NAME"
  if ! start_and_wait; then
    show_log "$since"
    systemctl stop "$NAME"
    systemctl disable --quiet "$NAME"
    die "It didn't start properly, so it is off."
  fi
  running
}

cmd_restart() {
  local since
  need_installed
  # First, so that a mistake in the settings doesn't turn it off.
  check_settings "$(current)"
  since=$(now)
  say "Restarting. This can take a minute."
  systemctl enable --quiet "$NAME"
  # systemd does both parts, so interrupting this can't leave it off.
  systemctl restart "$NAME"
  if ! wait_until_healthy; then
    show_log "$since"
    die "It doesn't work with these settings, so nothing is stopped on time. It keeps trying." \
      "The lines above say why. Change them with: sudo nano $SETTINGS" \
      "Then run: $AGAIN restart"
  fi
  running
}

cmd_stop() {
  need_installed
  systemctl disable --quiet "$NAME"
  systemctl stop "$NAME"
  say "It is off, also after the machine starts again. Nothing is started or stopped, and" \
    "nobody is warned, until you run: $AGAIN start"
}

cmd_check() {
  need_installed
  check_settings "$(current)"
  say "The settings are right."
}

cmd_upgrade() {
  local new old
  need_installed
  new=$(version_here)
  old=$(current)
  [ "$new" != "$old" ] ||
    die "Version $old is in use already. Run this in the folder of the new release."
  dpkg --compare-versions "$new" gt "$old" ||
    die "Version $new is older than $old. To go back, run: $AGAIN rollback"

  check_machine
  check_space "$(du -sk "$HERE" | cut -f1)"
  say "Copying version $new to $ROOT"
  copy_release "$new"
  # While the old one still runs: whether the new one works on this machine, and with
  # these settings.
  check_settings "$new"

  change_to "$new" "$(backup_name "$old" "before-$new")"
  result "Version $new"
  if [ -n "$SAVED" ]; then say "To go back to $old, run: $AGAIN rollback"; fi
}

cmd_rollback() {
  local old new backup from=""
  need_installed
  old=$(current)
  backup=$(rollback_backup)
  [ -n "$backup" ] ||
    die "There is no version to go back to, because there is no backup from before version $old."
  new=$(backup_version "$backup")
  [ -d "$ROOT/versions/$new" ] || die "Version $new isn't on this machine any more."

  if [ "$(migrations "$old")" = "$(migrations "$new")" ]; then
    say "Version $new uses the same database as $old, so nothing that people did since is lost."
  else
    from=$backup
    cat <<END
Version $old changed the database, and $new can't use it like that. So this also puts back
the database from just before the upgrade, $backup

$(what_is_lost)
END
  fi
  confirm "Go back from $old to $new?"

  check_space
  check_settings "$new"
  change_to "$new" "$(backup_name "$old" before-rollback)" "$from"
  result "Version $new"
}

what_is_lost() {
  cat <<END
WHAT PEOPLE DID SINCE THEN IS LOST: schedules, stop times, locks, provider accounts and
settings. An instance whose old stop time has passed can be stopped straight away. If that
backup is more than a few minutes old, first set POWER_ACTIONS=dry_run in
$SETTINGS, look at the stop times after this, and then go live again.

The database as it is now is backed up first.

END
}

cmd_backup() {
  local name
  need_installed
  [ -f "$DATA/app.db" ] || die "There is no database yet. It is made at the first start."
  check_space
  name=$(backup_name "$(current)" manual)
  backup_running "$name"
  say "The backup is $BACKUPS/$name" "Copy it to another machine too, in case this one is lost." \
    "Backups that you make stay until you remove them."
}

cmd_backups() {
  need_installed
  if [ -z "$(ls -A "$BACKUPS" 2>/dev/null)" ]; then
    say "There are no backups yet."
  else
    say "The newest is last. A name has the time in UTC, the version, and what it was for."
    (cd "$BACKUPS" && du -sh -- * | sort -k 2)
  fi
}

cmd_restore() {
  local name version
  need_installed
  name=$(basename "${FROM:-}")
  if [ -z "$name" ] || [ ! -f "$BACKUPS/$name/app.db" ]; then
    die "Say which backup, such as: $AGAIN restore FROM=20270131T180500Z-0.19.0-manual" \
      "To see them all, run: $AGAIN backups"
  fi
  version=$(backup_version "$name")
  dpkg --compare-versions "$version" le "$(current)" ||
    die "That backup is from version $version, which is newer than $(current)." \
      "Upgrade to $version first."
  say "This puts back the database from $name" "" "$(what_is_lost)" ""
  confirm "Put it back?"
  check_space
  check_settings "$(current)"
  change_to "$(current)" "$(backup_name "$(current)" before-restore)" "$name"
  result "The database from $name is back, and version $(current)"
}

cmd_status() {
  local answer="" running
  need_installed
  if is_on; then answer=$(health); fi
  if ! is_on; then
    running="NO, so nothing is stopped on time"
  elif [ "$answer" = "ok $(current)" ]; then
    running="yes, and healthy, since $(systemctl show --property=ActiveEnterTimestamp --value "$NAME")"
  else
    running="yes, but NOT HEALTHY: ${answer:-it gives no answer}"
  fi
  say "Version    $(current)" \
    "Running    $running" \
    "At boot    $(systemctl is-enabled "$NAME" 2>/dev/null || true)" \
    "Mode       $(power)" \
    "Address    $(setting PUBLIC_URL "")" \
    "Versions   $(find "$ROOT/versions" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort -V | paste -sd' ')" \
    "Backups    $(find "$BACKUPS" -mindepth 1 -maxdepth 1 -type d | wc -l)"
  [ "$answer" = "ok $(current)" ]
}

cmd_logs() {
  need_installed
  exec journalctl --unit "$NAME" --lines 100 --follow
}

case "${1:-help}" in
  help) cmd_help ;;
  # Only the Debian package needs this one by itself.
  recover)
    need_root "$1"
    only_one
    recover
    ;;
  # These only look, so they don't wait for anything.
  status | logs | backups)
    need_root "$1"
    "cmd_$1"
    ;;
  install | start | stop | restart | check | upgrade | rollback | backup | restore)
    need_root "$1"
    only_one
    case "$1" in start | restart | upgrade | rollback | restore) recover ;; esac
    "cmd_$1"
    ;;
  *) die "There is no \"$1\". Run make to see what there is." ;;
esac
