#!/bin/bash
# Makes the tarball that a server installs: tmp/release/cloud_scheduler-<version>-debian-<cpu>.tar.gz
# and the same as a Debian package, with deb.sh.
# It has only what is committed. Run it with "make package", or "make release" to test first.
#
# CONTAINER picks podman or docker, and CONTAINER_FLAGS adds to the build command, such as
# --cgroup-parent=... to limit what it uses.
set -euo pipefail
cd "$(dirname "$0")/.."

die() {
  printf '%s\n' "$@" >&2
  exit 1
}

[ -z "$(git status --porcelain)" ] ||
  die "Commit or put away your changes first, so that a version always means the same files."

if [ -z "${CONTAINER:-}" ]; then
  if command -v podman >/dev/null; then
    CONTAINER=podman
  elif command -v docker >/dev/null; then
    CONTAINER=docker
  else
    die "This needs podman or docker, to build on Debian. Run: bin/install-requirements release"
  fi
fi

version=$(sed -n 's/^ *version: "\(.*\)",$/\1/p' mix.exs)
elixir=$(sed -n 's/^elixir \([0-9.]*\).*/\1/p' .tool-versions)
otp=$(sed -n 's/^elixir .*-otp-//p' .tool-versions)
erlang=$(sed -n 's/^erlang //p' .tool-versions)
grep -qx "ARG ELIXIR=$elixir" install/Containerfile ||
  die "install/Containerfile has another Elixir than .tool-versions, which says $elixir."
grep -q "^FROM docker.io/hexpm/erlang:$erlang-" install/Containerfile ||
  die "install/Containerfile has another Erlang than .tool-versions, which says $erlang."
grep -q "/elixir-otp-$otp.zip " install/Containerfile ||
  die "install/Containerfile has an Elixir for another Erlang than .tool-versions, which says $otp."

work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
mkdir "$work/source" "$work/built"
git archive HEAD | tar -x -C "$work/source"

echo "Building version $version on Debian 12 with $CONTAINER. The first time takes some minutes."
# shellcheck disable=SC2086
"$CONTAINER" build ${CONTAINER_FLAGS:-} --file install/Containerfile \
  --output "type=local,dest=$work/built" "$work/source"

name=cloud_scheduler-$version-debian-$(cat "$work/built/ARCH")
package=$work/$name
mkdir "$package"
mv "$work/built/app" "$work/built/ARCH" "$package/"
cp install/package/* CHANGELOG.md LICENSE README.md requirements.yml "$package/"
cp -R docs "$package/docs"
echo "$version" >"$package/VERSION"
awk '/^[a-z]/ { run = ($1 == "run:") } run && $1 == "-" && $2 == "name:" { print $3 }' \
  requirements.yml >"$package/PACKAGES"

mkdir -p tmp/release
tar -C "$work" --sort=name --owner=0 --group=0 --numeric-owner \
  --mtime="@$(git log -1 --format=%ct)" -cf - "$name" | gzip -n >"tmp/release/$name.tar.gz"
(cd tmp/release && sha256sum "$name.tar.gz" >"$name.tar.gz.sha256")

echo
echo "Made these two, $(du -h --apparent-size "tmp/release/$name.tar.gz" | cut -f1) in all. For make install on a server:"
echo "  $PWD/tmp/release/$name.tar.gz"
echo "  $PWD/tmp/release/$name.tar.gz.sha256"

if command -v dpkg-deb >/dev/null; then
  FROM="tmp/release/$name.tar.gz" bash install/deb.sh
else
  echo
  echo "There is no .deb, because this machine has no dpkg-deb. Debian and Ubuntu have it."
fi
