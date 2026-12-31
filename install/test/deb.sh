# shellcheck shell=bash
# The same release as a .deb. on-server.sh reads this, with everything that it has defined.
# shellcheck disable=SC2154
DEB=$(ls /root/cloud-scheduler_*.deb)
export DEBIAN_FRONTEND=noninteractive

apt_install() { apt-get install --yes "$@"; }
state() { [ "$(dpkg-query --show --showformat='${db:Status-Status} ${Version}' cloud-scheduler 2>&1)" = "$1" ]; }
off() { ! systemctl is-active --quiet cloud_scheduler; }
no_later() { ! sqlite3 "file:$DATA/app.db?mode=ro" .tables | grep -qw later; }

cut_off() {
  pkill -KILL -f scheduler.sh
  pkill -KILL -x dpkg
  wait
  # What it was waiting for, such as "sleep 3", still holds its lock.
  sleep 6
}

# The package of a later version. See later.
later_deb() {
  local to=$1 dir=/root/deb-$1
  later "$@"
  dpkg-deb --raw-extract "$DEB" "$dir"
  rm -r "$dir/usr/lib/cloud-scheduler"
  mv "/home/someone/later-$to" "$dir/usr/lib/cloud-scheduler"
  sed -i "s/$V/$to/g" "$dir"/DEBIAN/{control,preinst,postinst}
  dpkg-deb --root-owner-group -Znone --build "$dir" "/root/later-$to.deb" >/dev/null
  rm -r "$dir"
}

echo " Install"
it "installs" apt_install "$DEB"
said "not started yet"
said "sudo make -C /opt/cloud_scheduler/current start"
it "dpkg has it" state "installed $V"
it "its files are as they were packed" dpkg --verify cloud-scheduler
it "the settings are for root only" [ "$(stat -c %a:%U "$ENV")" = 600:root ]
it "there is a secret in them" grep -qE '^SECRET_KEY_BASE=.{64}$' "$ENV"
it "nothing runs yet" off
it "can be installed again before the settings are there" apt_install --reinstall "$DEB"
it "and nothing runs yet" off
set_to PUBLIC_URL https://scheduler.example.com
echo "# mine" >>"$ENV"
it "starts" here start
it "and is healthy" healthy "$V"
it "someone signs in" visit first@example.com
PID=$(pid)
it "installs the same version again" apt_install --reinstall "$DEB"
it "and leaves it running" [ "$(pid)" = "$PID" ]

echo " Upgrade"
later_deb "$V1"
it "upgrades" apt_install "/root/later-$V1.deb"
it "to the new version" healthy "$V1"
it "dpkg has that one" state "installed $V1"
it "with its data" people_are first@example.com
it "and its settings" grep -q '^# mine$' "$ENV"
it "and a backup from before" people "$BACKUPS/$(newest "before-$V1")/app.db"
it "someone else signs in" visit second@example.com
refuses "rollback" "doesn't install an older one" apt_install --allow-downgrades "$DEB"
it "and keeps the new one" healthy "$V1"
it "for dpkg too" state "installed $V1"

echo " Rollback"
it "goes back" here rollback YES=1
it "to the old version" healthy "$V"
it "then dpkg can have the old one too" apt_install --allow-downgrades "$DEB"
it "and has it" state "installed $V"
it "which still runs" healthy "$V"

echo " Settings that a new version doesn't take"
set_to POWER_ACTIONS maybe
PID=$(pid)
refuses "POWER_ACTIONS must be" "says what is wrong" apt_install "/root/later-$V1.deb"
said "NOT IN USE"
it "and never stopped the old one" [ "$(pid)" = "$PID" ]
set_to POWER_ACTIONS dry_run
it "goes on when they are right" dpkg --configure cloud-scheduler
it "to the new version" healthy "$V1"
it "for dpkg too" state "installed $V1"

echo " A broken upgrade, which changes the database first"
later_deb "$V2" "CREATE TABLE later (id INTEGER)" "THIS IS NOT SQL"
refuses "is running again, with its database as it was" "goes back by itself" apt_install "/root/later-$V2.deb"
said "syntax error"
said "Stay with version $V1"
it "to the old version" healthy "$V1"
it "with the old database" no_later
it "and nothing is lost" people_are "first@example.com second@example.com"
it "dpkg says that it isn't finished" state "half-configured $V2"
refuses "is older" "an even older one is refused" apt_install --allow-downgrades "$DEB"
it "and dpkg still says that it isn't finished" state "unpacked $V2"
it "the old package puts that right" apt_install --allow-downgrades "/root/later-$V1.deb"
it "for dpkg too" state "installed $V1"
it "and it still runs" healthy "$V1"

echo " An upgrade that is interrupted with Ctrl and C"
later_deb "$V3" "CREATE TABLE later (id INTEGER)"
env --default-signal=INT setsid dpkg --install "/root/later-$V3.deb" >"$OUT" 2>&1 </dev/null &
UPGRADE=$!
wait_for grep -q "^Starting version" "$OUT"
kill -INT -- "-$UPGRADE"
wait "$UPGRADE" && fail "The upgrade went on"
said "interrupted"
said "NOT IN USE"
it "goes back before dpkg is done" healthy "$V1"
it "and nothing is lost" people_are "first@example.com second@example.com"
it "and works the next time" dpkg --configure cloud-scheduler
it "with the new version" healthy "$V3"

echo " An upgrade that is cut off, as by a power failure"
later_deb "$V4" "CREATE TABLE later2 (id INTEGER)" "THIS IS NOT SQL"
dpkg --install "/root/later-$V4.deb" >"$OUT" 2>&1 </dev/null &
wait_for grep -q "^Starting version" "$OUT"
sleep 1
cut_off
it "it was halfway" [ "$(cat "$CURRENT/VERSION")" = "$V4" ]
refuses "is running again, with its database as it was" "goes back the next time" dpkg --configure cloud-scheduler
it "to the old version" healthy "$V3"
it "and nothing is lost" people_are "first@example.com second@example.com"
it "the old package puts dpkg right" apt_install --allow-downgrades "/root/later-$V3.deb"
later_deb "$V5"
dpkg --install "/root/later-$V5.deb" >"$OUT" 2>&1 </dev/null &
wait_for grep -q "^Starting version" "$OUT"
cut_off
it "one that works" wait_for healthy "$V5"
it "is accepted the next time" dpkg --configure cloud-scheduler
said "is all there"
it "also by dpkg" state "installed $V5"

echo " Remove"
later_deb "$V6"
it "unpacks a new one, and is cut off there" dpkg --unpack "/root/later-$V6.deb"
echo "someone's" >/opt/cloud_scheduler/other
it "removes it" apt-get remove --yes cloud-scheduler
said "NOTHING IS STOPPED"
it "it is off" off
it "its service is gone" bash -c '! systemctl cat cloud_scheduler'
it "and so is the app, but nobody else's file" [ "$(find /opt/cloud_scheduler -mindepth 1 -printf '%f\n' | sort | xargs)" = "other versions" ]
it "the settings are still there" grep -q '^# mine$' "$ENV"
it "and the database" people_are "first@example.com second@example.com"
it "and the backups" [ -d "$BACKUPS/$(newest "before-$V1")" ]
refuses "Install version" "an older one doesn't get that database" apt_install --allow-downgrades "/root/later-$V3.deb"
it "installs again" apt_install "/root/later-$V6.deb"
it "next to someone else's file" [ -e /opt/cloud_scheduler/other ]
it "and starts, with what it had" here start
it "with everybody" people_are "first@example.com second@example.com"
it "purges it" apt-get purge --yes cloud-scheduler
it "the settings are gone" [ ! -e "$ENV" ]
it "and never the database" people_are "first@example.com second@example.com"
it "nor the backups" [ -d "$BACKUPS/$(newest "before-$V1")" ]
it "dpkg has forgotten it" bash -c '! dpkg-query --show cloud-scheduler'

echo " After a tarball"
rm -r "${DATA:?}" "${BACKUPS:?}"
cd "$FOLDER" || exit 1
it "installs the tarball" make -s install
set_to PUBLIC_URL https://scheduler.example.com
echo "# mine" >>"$ENV"
it "starts" here start
it "someone signs in" visit first@example.com
it "and someone else" visit second@example.com
it "the package takes it over" apt_install "/root/later-$V1.deb"
it "with the new version" healthy "$V1"
it "its settings" grep -q '^# mine$' "$ENV"
it "and its data" people_are "first@example.com second@example.com"
later "$V2"
mv "/home/someone/later-$V2" /home/someone/tarball
it "is removed" apt-get remove --yes cloud-scheduler
cd "/home/someone/tarball" || exit 1
it "the tarball can come back" make -s install
it "and start" here start
it "purging what was left of the package" apt-get purge --yes cloud-scheduler
said "The settings stay"
it "doesn't touch the settings" grep -q '^# mine$' "$ENV"
it "and it still runs" healthy "$V2"
