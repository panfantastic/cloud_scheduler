#!/bin/bash
# Tries the release in tmp/release on throwaway Debian machines: install, upgrade, a broken
# upgrade, rollback, backup, restore, crash and reboot. Then the same release as a .deb, on other
# ones. They have no network.
#
#   make test-install                      Debian 12 and 13
#   DEBIAN=trixie make test-install        only one
#   RELEASE=deb make test-install          only the .deb. The other is tarball
#
# Podman runs systemd in a container. RUN_FLAGS adds to its command, such as
# --cgroup-parent=... to limit what it uses.
set -euo pipefail
cd "$(dirname "$0")"

version=$(sed -n 's/^ *version: "\(.*\)",$/\1/p' ../../mix.exs)
tarball=$(ls ../../tmp/release/cloud_scheduler-"$version"-debian-*.tar.gz)
deb=$(ls ../../tmp/release/cloud-scheduler_"$version"_*.deb 2>/dev/null || true)
failed=""

[ -n "$deb" ] || [ "${RELEASE:-}" = tarball ] || {
  echo "There is no .deb of version $version in tmp/release. Run: make deb"
  exit 1
}

# try <debian> <tarball or deb>
try() {
  local debian=$1 machine=scheduler-test-$1-$2
  echo "== Debian $debian, $2"
  # shellcheck disable=SC2086
  podman build --quiet ${CONTAINER_FLAGS:-} --build-arg "DEBIAN=$debian" --tag "scheduler-test:$debian" . >/dev/null
  podman rm --force --ignore "$machine" >/dev/null 2>&1
  # Without its own namespaces, the service's protections couldn't be tried.
  # shellcheck disable=SC2086
  podman run --detach --name "$machine" --network=none --systemd=always \
    --cap-add=SYS_ADMIN --cap-add=SYS_PTRACE --security-opt=seccomp=unconfined --security-opt=apparmor=unconfined \
    --security-opt=unmask=ALL ${RUN_FLAGS:-} "scheduler-test:$debian" >/dev/null
  podman cp "$tarball" "$machine:/home/someone/"
  podman cp "$tarball.sha256" "$machine:/home/someone/"
  podman cp on-server.sh "$machine:/root/"
  podman cp deb.sh "$machine:/root/"
  if [ "$2" = deb ]; then podman cp "$deb" "$machine:/root/"; fi
  if podman exec "$machine" bash /root/on-server.sh "$2" &&
    podman restart "$machine" >/dev/null &&
    podman exec "$machine" bash /root/on-server.sh after-reboot; then
    [ -n "${KEEP:-}" ] || podman rm --force "$machine" >/dev/null
  else
    failed="$failed $debian ($2)"
    echo "Look around with: podman exec -it $machine bash"
  fi
}

for debian in ${DEBIAN:-bookworm trixie}; do
  for release in ${RELEASE:-tarball deb}; do
    try "$debian" "$release"
  done
done

[ -z "$failed" ] || {
  echo "FAILED on:$failed"
  exit 1
}
echo "Everything worked."
