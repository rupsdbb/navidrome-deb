#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Download Navidrome's own .deb of a release for this machine, checked like the build checks
# the tarball (the release's checksums file and GitHub's digests), for the migration test:
#
#   tests/fetch-upstream-deb.sh <version> <out-dir>     prints the path of the .deb
#   tests/upgrade-test.sh "$(tests/fetch-upstream-deb.sh 0.65.0 dist/upstream)" <new.deb>
#
# Uses RELEASES_API and DOWNLOAD_URL from config.env (GITHUB_TOKEN, if set, for the API).
set -euo pipefail
KIT=$(cd "$(dirname "$0")/.." && pwd)
V=${1:?usage: $0 <version> <out-dir>}; OUT=${2:?usage: $0 <version> <out-dir>}
# shellcheck source=../config.env.example
[ ! -f "$KIT/config.env" ] || . "$KIT/config.env"
RELEASES_API=${RELEASES_API:-https://api.github.com/repos/navidrome/navidrome/releases}
DOWNLOAD_URL=${DOWNLOAD_URL:-https://github.com/navidrome/navidrome/releases/download}
# shellcheck source=../lib/releases.sh
. "$KIT/lib/releases.sh"
A=navidrome_${V}_linux_$(dpkg --print-architecture).deb
URL=$(release_url "${DOWNLOAD_URL%/}" "$V")
mkdir -p "$OUT"; OUT=$(cd "$OUT" && pwd)
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
asset_digests "${RELEASES_API%/}" "$V" > "$T/digests"
curl -fsSL --retry 3 -o "$T/sums" "$URL/navidrome_checksums.txt"
[ "$(awk '$2 == "navidrome_checksums.txt" { print $1 }' "$T/digests")" = "$(sha256sum < "$T/sums" | cut -d' ' -f1)" ] \
  || { echo "navidrome_checksums.txt does not match GitHub's digest" >&2; exit 1; }
want=$(awk -v f="$A" '$2 == f || $2 == "./" f { print $1 }' "$T/sums")
[ -n "$want" ] && [ "$(awk -v f="$A" '$2 == f { print $1 }' "$T/digests")" = "$want" ] \
  || { echo "$A: the checksums file and GitHub's digest disagree (or list nothing)" >&2; exit 1; }
curl -fsSL --retry 3 -o "$T/$A" "$URL/$A"
[ "$(sha256sum < "$T/$A" | cut -d' ' -f1)" = "$want" ] || { echo "$A does not match its checksum" >&2; exit 1; }
mv -f "$T/$A" "$OUT/$A"
echo "$OUT/$A"
