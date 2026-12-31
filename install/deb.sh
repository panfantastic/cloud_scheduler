#!/bin/bash
# Makes a Debian package out of a release's tarball: tmp/release/cloud-scheduler_<version>_<cpu>.deb
# "make package" runs it too.
#
#   make deb                                          the version in mix.exs, from tmp/release
#   make deb FROM=cloud_scheduler-...-amd64.tar.gz    another one
#
# The package holds what the tarball does, and install/deb has what dpkg runs. Both use the
# release's own scheduler.sh.
set -euo pipefail

die() {
  printf '%s\n' "$@" >&2
  exit 1
}

if [ -n "${FROM:-}" ]; then
  tarball=$(realpath "$FROM")
  cd "$(dirname "$0")/.."
else
  cd "$(dirname "$0")/.."
  version=$(sed -n 's/^ *version: "\(.*\)",$/\1/p' mix.exs)
  tarball=$(find tmp/release -name "cloud_scheduler-$version-debian-*.tar.gz" 2>/dev/null | sort | head -n 1)
  [ -n "$tarball" ] ||
    die "There is no release of version $version in tmp/release yet. Make one with: make release"
fi
[ -f "$tarball" ] || die "There is no file $tarball"
command -v dpkg-deb >/dev/null || die "This needs dpkg-deb, which Debian and Ubuntu have."

work=$(mktemp -d)
trap 'rm -rf "${work:?}"' EXIT
lib=$work/deb/usr/lib/cloud-scheduler
doc=$work/deb/usr/share/doc/cloud-scheduler
mkdir -p "$lib" "$doc" "$work/deb/DEBIAN"
tar -xzf "$tarball" -C "$lib" --strip-components=1 --no-same-owner
[ -f "$lib/scheduler.sh" ] && [ -f "$lib/VERSION" ] || die "$tarball isn't a release of the scheduler."

version=$(cat "$lib/VERSION")
arch=$(cat "$lib/ARCH")
cp "$lib/LICENSE" "$doc/copyright"
for script in preinst postinst postrm; do
  sed "s/@VERSION@/$version/g" "install/deb/$script" >"$work/deb/DEBIAN/$script"
done
(cd "$work/deb" && find usr -type f -print0 | sort -z | xargs -0 md5sum) >"$work/deb/DEBIAN/md5sums"
# libc6: the release is built on Debian 12, and doesn't start with an older one.
cat >"$work/deb/DEBIAN/control" <<END
Package: cloud-scheduler
Version: $version
Architecture: $arch
Maintainer: $(sed -n 's/^Copyright (c) [0-9]* //p' "$lib/LICENSE")
Section: admin
Priority: optional
Installed-Size: $(du -sk "$work/deb/usr" | cut -f1)
Depends: $(paste -sd, "$lib/PACKAGES" | sed 's/,/, /g'), systemd, libc6 (>= 2.36)
Description: Starts and stops EC2 instances on a schedule
 A web app where people say when their instances are on, with warnings in Slack
 before one stops. Its settings are in /etc/cloud_scheduler.env.
END

# The same files and times as in the tarball, so the same tarball gives the same package
chmod -R u=rwX,go=rX "$work/deb"
chmod 755 "$work"/deb/DEBIAN/{preinst,postinst,postrm}
SOURCE_DATE_EPOCH=$(stat -c %Y "$lib/VERSION")
export SOURCE_DATE_EPOCH
find "$work/deb" -newermt "@$SOURCE_DATE_EPOCH" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +

mkdir -p tmp/release
deb=cloud-scheduler_${version}_$arch.deb
dpkg-deb --root-owner-group -Zxz --build "$work/deb" "tmp/release/$deb" >/dev/null
(cd tmp/release && sha256sum "$deb" >"$deb.sha256")

echo
echo "Made this package, $(du -h --apparent-size "tmp/release/$deb" | cut -f1), and its checksum:"
echo "  $PWD/tmp/release/$deb"
echo "To install it or upgrade to it, on the server: sudo apt install ./$deb"
