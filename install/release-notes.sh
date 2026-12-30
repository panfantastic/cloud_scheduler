#!/bin/bash
# Prints what CHANGELOG.md says about this version. With TAG, that has to be the version too.
set -euo pipefail
cd "$(dirname "$0")/.."

version=$(sed -n 's/^ *version: "\(.*\)",$/\1/p' mix.exs)
[ -z "${TAG:-}" ] || [ "$TAG" = "v$version" ] || {
  echo "The tag is $TAG, and mix.exs has version $version. Tag the commit with v$version." >&2
  exit 1
}

notes=$(awk -v start="## $version " '/^## / { on = (index($0, start) == 1); next } on' CHANGELOG.md)
[ -n "${notes//[[:space:]]/}" ] || {
  echo "CHANGELOG.md has nothing about version $version." >&2
  exit 1
}
# On the Releases page, a link within the project needs the whole address.
base=https://github.com/${GITHUB_REPOSITORY:-}/blob/${TAG:-master}
[ -z "${GITHUB_REPOSITORY:-}" ] || notes=${notes//](docs\//]($base/docs/}
printf '%s\n' "$notes"
