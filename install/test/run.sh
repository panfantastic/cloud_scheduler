#!/bin/bash
# Tries the release in tmp/release on throwaway Debian machines: install, upgrade, a broken
# upgrade, rollback, backup, restore, crash and reboot. They have no network.
#
#   make test-install                      Debian 12 and 13
#   DEBIAN=trixie make test-install        only one
#
# Podman runs systemd in a container. RUN_FLAGS adds to its command, such as
# --cgroup-parent=... to limit what it uses.
set -euo pipefail
cd "$(dirname "$0")"

version=$(sed -n 's/^ *version: "\(.*\)",$/\1/p' ../../mix.exs)
tarball=$(ls ../../tmp/release/cloud_scheduler-"$version"-debian-*.tar.gz)
failed=""

for debian in ${DEBIAN:-bookworm trixie}; do
  echo "== Debian $debian"
  # shellcheck disable=SC2086
  podman build --quiet ${CONTAINER_FLAGS:-} --build-arg "DEBIAN=$debian" --tag "scheduler-test:$debian" . >/dev/null
  machine=scheduler-test-$debian
  podman rm --force --ignore "$machine" >/dev/null 2>&1
  # Without its own namespaces, the service's protections couldn't be tried.
  # shellcheck disable=SC2086
  podman run --detach --name "$machine" --network=none --systemd=always \
    --cap-add=SYS_ADMIN --cap-add=SYS_PTRACE --security-opt=seccomp=unconfined --security-opt=apparmor=unconfined \
    --security-opt=unmask=ALL ${RUN_FLAGS:-} "scheduler-test:$debian" >/dev/null
  podman cp "$tarball" "$machine:/home/someone/"
  podman cp "$tarball.sha256" "$machine:/home/someone/"
  podman cp on-server.sh "$machine:/root/"
  if podman exec "$machine" bash /root/on-server.sh first &&
    podman restart "$machine" >/dev/null &&
    podman exec "$machine" bash /root/on-server.sh after-reboot; then
    [ -n "${KEEP:-}" ] || podman rm --force "$machine" >/dev/null
  else
    failed="$failed $debian"
    echo "Look around with: podman exec -it $machine bash"
  fi
done

[ -z "$failed" ] || {
  echo "FAILED on:$failed"
  exit 1
}
echo "Everything worked."
