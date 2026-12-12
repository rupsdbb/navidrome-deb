#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Build a Debian package of Navidrome from its official release program.
#
#   build-navidrome-deb.sh [VERSION] [options]
#
# VERSION is a Navidrome release such as 0.65.0 (default: the newest stable release on
# GitHub; pre-releases are never taken). The package is for this machine's architecture
# (amd64 or arm64).
#
# Trust: the release tarball must match both the release's checksums file and GitHub's own
# digest of the asset (and the checksums file its GitHub digest); Navidrome publishes no
# signatures. A release not yet listed in upstream-reviewed/releases stops the build for
# review (exit 3), as does a change of the licence, the tarball's file list or the
# program's command-line options; a listed release whose checksums file changed is refused.
#
# Options:
#   --workspace DIR   work directory (default: $NAVIDROME_DEB_WORKSPACE, else WORKSPACE)
#   --revision N      Debian revision (default: automatic, see below)
#   --message TEXT    extra changelog bullet (repeatable)
#   --no-lintian      skip the Lintian check
#   --clean           download and unpack this release again instead of using the cache
#   --check           preflight only: download, verify and compare upstream files
#   --accept-upstream after reviewing, record this release and the upstream files as reviewed
#   --prune N         afterwards keep only the N most recently built releases in the workspace
#                     (their downloads, unpacked files and packages in out/)
#
# Version: 0.65.0 -> 0.65.0-<revision>. Debian revision: 1 for a new release; the previous
# one again if nothing that goes into the package changed; previous+1 if the same release
# is rebuilt with different inputs (packaging, kit or settings).
set -euo pipefail

KIT=$(cd "$(dirname "$0")" && pwd)
ORIG_ARGS=("$@")
usage() { awk 'NR > 2 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit "${1:-0}"; }
for arg in "$@"; do case $arg in -h|--help) usage ;; esac; done
[ -f "$KIT/config.env" ] || { echo "missing $KIT/config.env: copy config.env.example to config.env and edit it" >&2; exit 2; }
# shellcheck source=config.env.example
. "$KIT/config.env"
case "${MAINTAINER:-}" in
  ""|*@example.org*) echo "set MAINTAINER in $KIT/config.env (it goes into the package)" >&2; exit 2 ;;
  *[!\ ]\ \<*@*\>) ;;
  *) echo "MAINTAINER in $KIT/config.env must look like \"Name <address>\", not \"$MAINTAINER\"" >&2; exit 2 ;;
esac
# NAVIDROME_RELEASES_API / NAVIDROME_DOWNLOAD_URL replace the config (tests: file:// URLs).
RELEASES_API=${NAVIDROME_RELEASES_API:-${RELEASES_API:-https://api.github.com/repos/navidrome/navidrome/releases}}
DOWNLOAD_URL=${NAVIDROME_DOWNLOAD_URL:-${DOWNLOAD_URL:-https://github.com/navidrome/navidrome/releases/download}}
RELEASES_API=${RELEASES_API%/}; DOWNLOAD_URL=${DOWNLOAD_URL%/}

VERSION=""; REVISION=""; MESSAGES=(); LINTIAN=1; CLEAN=0; CHECK_ONLY=0; ACCEPT=0; PRUNE=0
WS=${NAVIDROME_DEB_WORKSPACE:-${WORKSPACE:-$HOME/navidrome-deb-build}}
while [ $# -gt 0 ]; do
  case $1 in
    --workspace) WS=$2; shift 2 ;;
    --revision) REVISION=$2; shift 2 ;;
    --message) MESSAGES+=("$2"); shift 2 ;;
    --no-lintian) LINTIAN=0; shift ;;
    --clean) CLEAN=1; shift ;;
    --check) CHECK_ONLY=1; shift ;;
    --accept-upstream) ACCEPT=1; shift ;;
    --prune) PRUNE=$2; shift 2 ;;
    -h|--help) usage ;;
    -*) echo "unknown option $1" >&2; usage 2 ;;
    *) [ -z "$VERSION" ] || usage 2; VERSION=${1#v}; shift ;;
  esac
done
[[ -z $REVISION || $REVISION =~ ^[1-9][0-9]*$ ]] || { echo "--revision must be a positive integer" >&2; exit 2; }
[[ $PRUNE =~ ^[0-9]+$ ]] || { echo "--prune takes a number" >&2; exit 2; }

DEB_ARCH=$(dpkg --print-architecture)
case $DEB_ARCH in
  amd64) ELF="x86-64" ;;
  arm64) ELF="ARM aarch64" ;;
  *) echo "unsupported architecture $DEB_ARCH (amd64 and arm64 are supported)" >&2; exit 2 ;;
esac
if [ -z "${DIST:-}" ]; then DIST=$(. /etc/os-release && echo "${VERSION_CODENAME:-}"); fi
[ -n "$DIST" ] || { echo "cannot tell the Debian release; set DIST in config.env" >&2; exit 2; }
# Tests with stand-in programs: never run the program (version, --help, smoke test, manual page).
NO_RUN=${NAVIDROME_DEB_TEST_NO_RUN:-0}

NEED=(curl ca-certificates python3 dpkg-dev lintian util-linux iproute2 file help2man)
[ "$CHECK_ONLY" = 0 ] || NEED=(curl ca-certificates python3 dpkg-dev util-linux file)
missing_packages() {
  local p
  for p in "${NEED[@]}"; do
    dpkg-query -W -f='${Status}' "$p" 2>/dev/null | grep -q "install ok installed" || echo "$p"
  done
}

# Re-run in a clean environment and in a process group of our own. sudo, which may ask for a
# password, comes before that.
if [ -z "${NAVIDROME_DEB_CLEAN_ENV:-}" ]; then
  mapfile -t missing < <(missing_packages)
  if [ ${#missing[@]} -gt 0 ]; then
    command -v sudo >/dev/null 2>&1 || { echo "missing build dependencies: ${missing[*]} (install them as root and re-run)" >&2; exit 1; }
    echo "installing build dependencies: ${missing[*]}"
    sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "${missing[@]}" || {
      echo "could not install build dependencies (stale package lists? run: sudo apt-get update)" >&2; exit 1; }
  fi
  [ "$CHECK_ONLY" = 1 ] || [ "$NO_RUN" = 1 ] || unshare -rn true 2>/dev/null \
    || { echo "unprivileged user namespaces are required (unshare -rn)" >&2; exit 1; }
  exec env -i NAVIDROME_DEB_CLEAN_ENV=1 HOME="$HOME" USER="${USER:-$(id -un)}" LOGNAME="${LOGNAME:-$(id -un)}" \
    PATH=/usr/sbin:/usr/bin:/sbin:/bin LANG=C.UTF-8 TERM="${TERM:-dumb}" \
    ${NAVIDROME_DEB_WORKSPACE:+NAVIDROME_DEB_WORKSPACE="$NAVIDROME_DEB_WORKSPACE"} \
    ${NAVIDROME_RELEASES_API:+NAVIDROME_RELEASES_API="$NAVIDROME_RELEASES_API"} \
    ${NAVIDROME_DOWNLOAD_URL:+NAVIDROME_DOWNLOAD_URL="$NAVIDROME_DOWNLOAD_URL"} \
    ${NAVIDROME_DEB_TEST_NO_RUN:+NAVIDROME_DEB_TEST_NO_RUN="$NAVIDROME_DEB_TEST_NO_RUN"} \
    ${GITHUB_TOKEN:+GITHUB_TOKEN="$GITHUB_TOKEN"} \
    ${SOURCE_DATE_EPOCH:+SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH"} \
    setsid --wait bash "$KIT/$(basename "$0")" "${ORIG_ARGS[@]}"
fi
trap 'trap - INT TERM HUP; echo "interrupted; stopping all build processes" >&2; kill -TERM 0 2>/dev/null; exit 130' INT TERM HUP
# SOURCE_DATE_EPOCH from the environment dates a new changelog entry (and so every timestamp
# in the package); without it the entry gets the current time. Two builds of the same inputs
# with the same SOURCE_DATE_EPOCH, even in empty workspaces, give identical packages.
ENTRY_EPOCH=${SOURCE_DATE_EPOCH:-}; unset SOURCE_DATE_EPOCH
[[ -z $ENTRY_EPOCH || $ENTRY_EPOCH =~ ^[0-9]+$ ]] || { echo "SOURCE_DATE_EPOCH must be a number of seconds" >&2; exit 2; }

mkdir -p "$WS"; WS=$(cd "$WS" && pwd -P)
mkdir -p "$WS"/{cache,build,stage,out,state/"$DEB_ARCH",logs}
exec 9>"$WS/.lock"; flock -n 9 || { echo "another build is running in $WS" >&2; exit 1; }
export HOME=$WS/xdg/home XDG_CONFIG_HOME=$WS/xdg/config XDG_CACHE_HOME=$WS/xdg/cache
mkdir -p "$HOME" "$XDG_CONFIG_HOME" "$XDG_CACHE_HOME"
export TMPDIR=$WS/tmp; mkdir -p "$TMPDIR"; find "$TMPDIR" -mindepth 1 -maxdepth 1 -mmin +1440 -exec rm -rf {} +
printf '%s\n' 'connect-timeout = 20' 'speed-limit = 1024' 'speed-time = 60' 'retry = 3' 'retry-delay = 5' > "$HOME/.curlrc"
LOG=$WS/logs/build-$(date +%Y%m%d-%H%M%S).log
exec > >(tee -a "$LOG") 2>&1
T0=$(date +%s)
step() { printf '\n=== [%s +%ss] %s\n' "$(date +%T)" "$(( $(date +%s) - T0 ))" "$*"; }
die() { echo "ERROR: $*" >&2; exit 1; }
review() { printf 'STOPPED FOR REVIEW: %s\n' "$*" >&2; exit 3; }
STATE=$WS/state/$DEB_ARCH
REVIEWED=$KIT/upstream-reviewed
PINS=$REVIEWED/releases
# shellcheck source=lib/releases.sh
. "$KIT/lib/releases.sh"

step "Host prerequisites"
mapfile -t missing < <(missing_packages)
[ ${#missing[@]} -eq 0 ] || die "build dependencies still missing: ${missing[*]}"
echo "building for $DEB_ARCH, $DIST"

# ----------------------------------------------------------------------------- release
if [ -z "$VERSION" ]; then
  step "Newest stable release ($RELEASES_API)"
  VERSION=$(latest_release "$RELEASES_API") || die "cannot list the releases at $RELEASES_API (network? GitHub's rate limit?)"
  [ -n "$VERSION" ] || die "no stable release found at $RELEASES_API"
fi
valid_release "$VERSION" || die "'$VERSION' is not a stable Navidrome release (e.g. 0.65.0)"
URL=$(release_url "$DOWNLOAD_URL" "$VERSION")
TARBALL=navidrome_${VERSION}_linux_$DEB_ARCH.tar.gz
SUMS=navidrome_checksums.txt
echo "Navidrome $VERSION; $URL/"

step "Download"
DL=$WS/cache/$VERSION
[ "$CLEAN" = 0 ] || rm -rf "$DL" "$WS/build/$VERSION-$DEB_ARCH"
mkdir -p "$DL"
# GitHub's digests and the checksums file are fetched on every build.
asset_digests "$RELEASES_API" "$VERSION" > "$DL/github-digests.part" \
  || die "cannot read GitHub's asset digests of v$VERSION from $RELEASES_API"
mv -f "$DL/github-digests.part" "$DL/github-digests"
unset GITHUB_TOKEN   # only for the API: never in the environment of upstream's program
curl -fsSL -o "$DL/$SUMS.part" "$URL/$SUMS" || die "cannot download $URL/$SUMS"
mv -f "$DL/$SUMS.part" "$DL/$SUMS"
gh_sum() { awk -v f="$1" '$2 == f { print $1 }' "$DL/github-digests"; }
sum_of() { awk -v f="$1" '$2 == f || $2 == "./" f || $2 == "*" f { print $1 }' "$DL/$SUMS"; }
SUMS_SHA=$(sha256sum < "$DL/$SUMS" | cut -d' ' -f1)
[ "$(gh_sum "$SUMS")" = "$SUMS_SHA" ] || die "$SUMS ($SUMS_SHA) does not match GitHub's digest ($(gh_sum "$SUMS"))"
WANT=$(sum_of "$TARBALL")
[[ $WANT =~ ^[0-9a-f]{64}$ ]] || die "$SUMS lists no $TARBALL"
[ "$(gh_sum "$TARBALL")" = "$WANT" ] || die "$SUMS ($WANT) and GitHub's digest ($(gh_sum "$TARBALL")) of $TARBALL differ"
if [ -f "$DL/$TARBALL" ] && [ "$(sha256sum < "$DL/$TARBALL" | cut -d' ' -f1)" = "$WANT" ]; then
  echo "cached: $TARBALL"
else
  echo "downloading $TARBALL"
  curl -fsSL -o "$DL/$TARBALL.part" "$URL/$TARBALL" || die "cannot download $URL/$TARBALL"
  [ "$(sha256sum < "$DL/$TARBALL.part" | cut -d' ' -f1)" = "$WANT" ] || { rm -f "$DL/$TARBALL.part"; die "$TARBALL does not match $SUMS"; }
  mv -f "$DL/$TARBALL.part" "$DL/$TARBALL"
fi
echo "$TARBALL matches $SUMS and GitHub's digest ($WANT); $SUMS matches GitHub's digest ($SUMS_SHA)"

# ----------------------------------------------------------------------------- unpack
BLD=$WS/build/$VERSION-$DEB_ARCH
if [ ! -e "$BLD/.done" ] || [ "$(cat "$BLD/.done")" != "$WANT" ]; then
  rm -rf "$BLD" "$BLD.part"; mkdir -p "$BLD.part"
  tar -xzf "$DL/$TARBALL" -C "$BLD.part" --no-same-owner --no-same-permissions || die "$TARBALL does not unpack"
  echo "$WANT" > "$BLD.part/.done"; mv "$BLD.part" "$BLD"
fi
touch "$BLD"
[ -f "$BLD/navidrome" ] || die "the release has no navidrome program at the top of the tarball"
[ -f "$BLD/LICENSE" ] || die "the release has no LICENSE"
file -b "$BLD/navidrome" | grep -q "^ELF 64-bit LSB .*, $ELF," \
  || die "navidrome is not a $DEB_ARCH program: $(file -b "$BLD/navidrome")"
chmod 0755 "$BLD/navidrome"

# ----------------------------------------------------------------------------- review gate
step "Review gate"
if [ "$ACCEPT" = 1 ]; then
  touch "$PINS"
  old=$(awk -v v="$VERSION" '$1 == v { print $2 }' "$PINS")
  [ -z "$old" ] || [ "$old" = "$SUMS_SHA" ] || die "release $VERSION was reviewed with $SUMS $old, now $SUMS_SHA: refusing"
  { awk -v v="$VERSION" '$1 != v' "$PINS"; echo "$VERSION $SUMS_SHA"; } | sort_releases > "$PINS.new"; mv -f "$PINS.new" "$PINS"
  # The snapshot of upstream files belongs to the newest accepted release: accepting an older
  # one (a rollback target, an upgrade baseline) must not replace it.
  if [ "$(newest_accepted "$PINS")" = "$VERSION" ]; then
    bash "$KIT/lib/drift.sh" snapshot "$BLD" "$REVIEWED"
    echo "recorded release $VERSION and its upstream files as reviewed in $REVIEWED (commit it)"
  else
    echo "recorded release $VERSION as reviewed in $PINS (commit it); the upstream files stay those of the newest release, $(newest_accepted "$PINS")"
  fi
  # The README's release badge follows the newest accepted release (what CI builds).
  bash "$KIT/lib/badge.sh" update "$KIT" || echo "warning: could not update the README's release badge" >&2
fi
pinned=$(awk -v v="$VERSION" '$1 == v { print $2 }' "$PINS" 2>/dev/null || true)
if [ -z "$pinned" ]; then
  # Shown with the release notes: what changed in the upstream files since the snapshot of
  # the newest reviewed release (accepting this one records them as the new snapshot).
  if [ -f "$REVIEWED/release-files" ] && ! bash "$KIT/lib/drift.sh" compare "$REVIEWED" "$BLD" > "$WS/logs/upstream-drift.diff"; then
    cat "$WS/logs/upstream-drift.diff"
    echo "the licence, the file list or the program's options differ from the reviewed snapshot (diff above, also in $WS/logs/upstream-drift.diff): check packaging/ against it as well"
  fi
  review "release $VERSION is not yet reviewed. Read its release notes:
  https://github.com/navidrome/navidrome/releases/tag/v$VERSION
then run: build-navidrome-deb.sh $VERSION --accept-upstream   and commit upstream-reviewed/"
fi
[ "$pinned" = "$SUMS_SHA" ] || die "release $VERSION was reviewed with $SUMS $pinned, now $SUMS_SHA (replaced upstream): refusing"
echo "release $VERSION reviewed ($SUMS $SUMS_SHA)"
NEWEST=$(newest_accepted "$PINS")
if [ "$VERSION" != "$NEWEST" ]; then
  echo "an older accepted release (the newest is $NEWEST): the upstream-file comparison applies to the newest only"
elif ! bash "$KIT/lib/drift.sh" compare "$REVIEWED" "$BLD" > "$WS/logs/upstream-drift.diff"; then
  cat "$WS/logs/upstream-drift.diff"
  review "the licence, the release's file list or the program's options changed since the last
  review (diff above, also in $WS/logs/upstream-drift.diff). Check packaging/ and this script
  against it, then re-run with --accept-upstream and commit upstream-reviewed/."
else
  echo "licence, file list and command-line options match the reviewed copies"
fi
if [ "$CHECK_ONLY" = 1 ]; then step "Preflight passed (--check)"; exit 0; fi

# ----------------------------------------------------------------------------- program
step "Program"
file -b "$BLD/navidrome"
if [ "$NO_RUN" = 1 ]; then
  echo "(stand-in program: not run)"
else
  "$BLD/navidrome" --version 2>&1 | head -n 1 | grep -q "^$VERSION " \
    || die "navidrome --version does not report $VERSION: $("$BLD/navidrome" --version 2>&1 | head -n 1)"
  "$BLD/navidrome" --version 2>&1 | head -n 1
fi
# Shared libraries the program needs (Navidrome's release program is dynamically linked):
# their packages from dpkg-shlibdeps, in a scratch source tree.
SH=$(mktemp -d)
mkdir -p "$SH/debian"
printf 'Source: navidrome\n\nPackage: navidrome\nArchitecture: any\n' > "$SH/debian/control"
SHLIBS=$(cd "$SH" && dpkg-shlibdeps -O -e"$BLD/navidrome" 2>/dev/null | sed -n 's/^shlibs:Depends=//p') \
  || die "dpkg-shlibdeps could not work out the program's library dependencies"
rm -rf "$SH"
echo "shared library dependencies: ${SHLIBS:-none (static program)}"

# ----------------------------------------------------------------------------- revision & changelog
step "Version and changelog"
FPR=$( { echo "$VERSION $DEB_ARCH $DIST $WANT $SUMS_SHA $SHLIBS"
         printf '%s\n' "MAINTAINER=$MAINTAINER" "COPYRIGHT_YEARS=${COPYRIGHT_YEARS:-}"
         grep -v '^[[:space:]]*#' "$KIT/build-navidrome-deb.sh"
         cd "$KIT" && find packaging lib/smoke-test.sh -type f -print0 | sort -z | xargs -0 sha256sum; } | sha256sum | cut -d' ' -f1)
LAST_UPSTREAM=""; LAST_REVISION=""; LAST_FPR=""
# shellcheck source=/dev/null
[ -f "$STATE/last.env" ] && . "$STATE/last.env"
# State without a Debian revision comes from an older layout of this kit (it published
# Navidrome's own .deb): not a build of this package, so this one starts afresh.
if [ -n "$LAST_UPSTREAM" ] && [ -z "$LAST_REVISION" ]; then
  echo "note: $STATE/last.env is from an older layout of this kit (no Debian revision): ignored; this build starts the changelog afresh"
  LAST_UPSTREAM=""; LAST_FPR=""
  rm -f "$STATE/changelog"
fi
if [ -n "$REVISION" ]; then :
elif [ -z "$LAST_UPSTREAM" ] || [ "$VERSION" != "$LAST_UPSTREAM" ]; then REVISION=1
elif [ "$FPR" = "$LAST_FPR" ]; then REVISION=$LAST_REVISION
else REVISION=$((LAST_REVISION + 1)); fi
DEB_VERSION=$VERSION-$REVISION
if [ -n "$LAST_UPSTREAM" ] && dpkg --compare-versions "$DEB_VERSION" lt "$LAST_UPSTREAM-$LAST_REVISION"; then
  die "$DEB_VERSION is older than the last build $LAST_UPSTREAM-$LAST_REVISION in this workspace"
fi
if [ "$DEB_VERSION" = "$LAST_UPSTREAM-$LAST_REVISION" ] && [ "$FPR" != "$LAST_FPR" ]; then
  die "the inputs changed since $DEB_VERSION was built; use --revision $((LAST_REVISION + 1)) or leave --revision out"
fi
if [ ${#MESSAGES[@]} -gt 0 ] && [ "$DEB_VERSION" = "$LAST_UPSTREAM-$LAST_REVISION" ]; then
  die "--message needs a new changelog entry, but nothing changed since $DEB_VERSION; add --revision $((REVISION + 1))"
fi
echo "package version $DEB_VERSION (inputs $FPR; last build ${LAST_UPSTREAM:-none}${LAST_REVISION:+-$LAST_REVISION})"

bullet() { printf '%s\n' "$*" | fold -s -w 74 | sed -e 's/ *$//' -e '1s/^/  * /' -e '2,$s/^/    /'; }
CHANGELOG=$(mktemp)
if [ "$DEB_VERSION" = "$LAST_UPSTREAM-$LAST_REVISION" ]; then
  cp "$STATE/changelog" "$CHANGELOG"
else
  {
    echo "navidrome ($DEB_VERSION) $DIST; urgency=medium"; echo
    if [ -z "$LAST_UPSTREAM" ]; then
      bullet "Initial package of Navidrome $VERSION from the official release program ($TARBALL)."
    elif [ "$VERSION" != "$LAST_UPSTREAM" ]; then
      bullet "New upstream release $VERSION."
    else
      bullet "Rebuild of $VERSION with updated packaging."
    fi
    bullet "Release tarball verified against $SUMS and GitHub's digests."
    for m in "${MESSAGES[@]}"; do bullet "$m"; done
    # The entry must be dated after the one before it (Lintian rejects an entry without a new
    # date), also when SOURCE_DATE_EPOCH is older: one second after it, still deterministic.
    epoch=${ENTRY_EPOCH:-$(date +%s)}
    if [ -f "$STATE/changelog" ]; then
      prev=$(dpkg-parsechangelog -l "$STATE/changelog" -S Timestamp)
      [ "$epoch" -gt "$prev" ] || epoch=$((prev + 1))
    fi
    echo; echo " -- $MAINTAINER  $(if [ -n "$ENTRY_EPOCH" ]; then LC_ALL=C date -R -u -d "@$epoch"; else date -R -d "@$epoch"; fi)"
    if [ -f "$STATE/changelog" ]; then echo; cat "$STATE/changelog"; fi
  } > "$CHANGELOG"
fi
dpkg-parsechangelog -l "$CHANGELOG" -S Version | grep -qx "$DEB_VERSION" || die "changelog does not parse"
long=$(sed -n '1,/^ -- /p' "$CHANGELOG" | awk '!/^ -- / && length > 80 { print NR ": " $0 }')
[ -z "$long" ] || die "changelog lines longer than 80 characters (Lintian rejects them):
$long"
sed -n '1,/^ -- /p' "$CHANGELOG"
SOURCE_DATE_EPOCH=$(dpkg-parsechangelog -l "$CHANGELOG" -S Timestamp 2>/dev/null) && [ -n "$SOURCE_DATE_EPOCH" ] \
  || die "the changelog has no valid date line (check MAINTAINER in config.env)"
export SOURCE_DATE_EPOCH

subst() {  # template -> stdout, failing on unresolved @PLACEHOLDERS@
  python3 -I - "$1" <<'PYEOF'
import os, re, sys
s = open(sys.argv[1]).read()
s = re.sub(r"@([A-Z][A-Z0-9_]*)@", lambda m: os.environ.get("TPL_" + m.group(1), m.group(0)), s)
left = sorted(set(re.findall(r"@[A-Z][A-Z0-9_]*@", s)))
if left:
    sys.exit(f"{sys.argv[1]}: unresolved {left}")
sys.stdout.write(s)
PYEOF
}
for v in DEB_VERSION DEB_ARCH MAINTAINER COPYRIGHT_YEARS TARBALL; do
  export "TPL_$v=${!v:-}"
done
export TPL_RELEASE_URL=$URL TPL_ND_VERSION=$VERSION TPL_DEPENDS="adduser, ffmpeg${SHLIBS:+, $SHLIBS}"

# ----------------------------------------------------------------------------- stage
step "Assembling the package"
ST=$WS/stage/navidrome
rm -rf "$ST"; mkdir -p "$ST/DEBIAN"
D=$ST/usr/share/doc/navidrome
install -d -m 0755 "$ST/usr/bin" "$ST/usr/sbin" "$ST/usr/share/man/man1" "$ST/usr/share/man/man8" \
  "$ST/usr/share/navidrome" "$D" "$ST/usr/share/lintian/overrides" "$ST/usr/lib/systemd/system"
install -m 0755 "$BLD/navidrome" "$ST/usr/bin/navidrome"
install -m 0755 "$KIT/packaging/navidrome-nginx" "$ST/usr/sbin/navidrome-nginx"
for u in navidrome.service navidrome-tls-renew.service navidrome-tls-renew.timer; do
  install -m 0644 "$KIT/packaging/$u" "$ST/usr/lib/systemd/system/$u"
done
install -m 0644 "$KIT/packaging/navidrome.toml" "$KIT/packaging/navidrome.default" "$KIT/packaging/nginx.env" \
  "$KIT/packaging/nginx-site.conf.in" "$ST/usr/share/navidrome/"
install -m 0755 "$KIT"/packaging/DEBIAN/{preinst,postinst,prerm,postrm} "$ST/DEBIAN/"
subst "$KIT/packaging/doc/copyright.in" > "$D/copyright"
subst "$KIT/packaging/doc/README.Debian.in" > "$D/README.Debian"
gzip -9n -c "$CHANGELOG" > "$D/changelog.Debian.gz"
[ ! -f "$BLD/README.md" ] || gzip -9n -c "$BLD/README.md" > "$D/README.md.gz"
install -m 0644 "$KIT/packaging/doc/lintian-overrides" "$ST/usr/share/lintian/overrides/navidrome"
# Manual pages from the programs' --help (upstream ships none). help2man runs the staged
# programs, on this build machine only; found through PATH, so that the usage line names the
# program, not the build directory.
if [ "$NO_RUN" = 1 ]; then
  printf '.TH NAVIDROME 1\n.SH NAME\nnavidrome \\- stand-in\n' | gzip -9n > "$ST/usr/share/man/man1/navidrome.1.gz"
else
  PATH=$ST/usr/bin:$PATH help2man --no-info --no-discard-stderr --version-string="$VERSION" \
      -n "music server and streamer compatible with Subsonic/Airsonic" navidrome \
    | gzip -9n > "$ST/usr/share/man/man1/navidrome.1.gz" || die "help2man failed for navidrome"
fi
help2man --no-info --no-discard-stderr --version-string="$DEB_VERSION" -s 8 \
    -n "manage the nginx HTTPS site and TLS certificate of Navidrome" "$ST/usr/sbin/navidrome-nginx" \
  | gzip -9n > "$ST/usr/share/man/man8/navidrome-nginx.8.gz" || die "help2man failed for navidrome-nginx"
for m in man1/navidrome.1.gz man8/navidrome-nginx.8.gz; do
  zcat "$ST/usr/share/man/$m" | grep -q '^\.SH' || die "empty manual page $m"
  ! zcat "$ST/usr/share/man/$m" | grep -qF "$WS" || die "the manual page $m names the build directory"
done
find "$ST" -type d -exec chmod 0755 {} +
find "$ST" -type f ! -path "$ST/usr/bin/*" ! -path "$ST/usr/sbin/*" ! -path "$ST/DEBIAN/*" -exec chmod 0644 {} +

export TPL_INSTALLED_SIZE
TPL_INSTALLED_SIZE=$(find "$ST" -path "$ST/DEBIAN" -prune -o \( -type f -printf '%s\n' -o -printf '1\n' \) | awk '{ s += int(($1 + 1023) / 1024) } END { print s }')
subst "$KIT/packaging/control.in" > "$ST/DEBIAN/control"
(cd "$ST" && find . -path ./DEBIAN -prune -o -type f -printf '%P\0' | LC_ALL=C sort -z | xargs -0 md5sum) > "$ST/DEBIAN/md5sums"
grep -E '^(Version|Installed-Size|Depends):' "$ST/DEBIAN/control"
if command -v systemd-analyze >/dev/null; then
  for u in navidrome.service navidrome-tls-renew.service navidrome-tls-renew.timer; do
    ua=$(systemd-analyze verify "$ST/usr/lib/systemd/system/$u" 2>&1 \
         | grep -v -E -e ': Command /usr/s?bin/navidrome(-nginx)? is not executable: No such file or directory$' \
                       -e ": Command 'man navidrome(-nginx)?\\([18]\\)' failed with code [0-9]+$" \
                       -e 'navidrome(-tls-renew)?.service: Unit (is|has) .*' || true)
    if [ -n "$ua" ]; then echo "systemd-analyze verify $u (not fatal):"; sed 's/^/  /' <<<"$ua"; else echo "systemd-analyze verify: $u OK"; fi
  done
fi

if [ "$NO_RUN" = 1 ]; then
  step "Smoke test (skipped: stand-in program)"
else
  step "Smoke test"
  bash "$KIT/lib/smoke-test.sh" "$ST" "$VERSION" || die "smoke test failed"
fi

# ----------------------------------------------------------------------------- package
step "Building the package"
INC=$WS/out/.incoming
rm -rf "$INC"; mkdir -p "$INC"
DEB=navidrome_${DEB_VERSION}_$DEB_ARCH.deb
find "$ST" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
dpkg-deb --root-owner-group -Zxz --build "$ST" "$INC/$DEB" >/dev/null
dpkg-deb --fsys-tarfile "$INC/$DEB" >/dev/null || die "$DEB does not read back completely"
{ echo "navidrome $DEB_VERSION"; echo "release $URL/"
  echo "tarball $TARBALL $WANT"; echo "$SUMS $SUMS_SHA"; echo "inputs $FPR"
  echo "built $(date -R) on $DIST"; } > "$INC/$DEB.buildinfo"
if [ "$LINTIAN" = 1 ]; then
  step "Lintian"
  rc=0; lintian -I --pedantic --tag-display-limit 0 "$INC/$DEB" > "$INC/$DEB.lintian" 2>&1 || rc=$?
  if [ "$rc" -gt 1 ] && ! grep -qE '^[EWIPXCO]: ' "$INC/$DEB.lintian"; then
    tail -5 "$INC/$DEB.lintian"; die "Lintian did not run (exit $rc); the package stays in $INC"
  fi
  if grep -qE '^[EW]: ' "$INC/$DEB.lintian"; then
    grep -E '^[EW]: ' "$INC/$DEB.lintian"
    cp "$INC/$DEB.lintian" "$WS/out/"; rm -rf "$INC"
    die "Lintian reported errors/warnings (see $WS/out/$DEB.lintian); package removed, state not updated"
  fi
  if grep -qE '^[IP]: ' "$INC/$DEB.lintian"; then echo "Lintian: no errors or warnings; info/pedantic:"
    grep -E '^[IP]: ' "$INC/$DEB.lintian" | sed 's/^\(I: navidrome: unused-override initial-upload-closes-no-bugs.*\)$/\1  (expected after revision 1)/'
  else echo "Lintian: clean (-I --pedantic)"; fi
fi
(cd "$INC" && sha256sum "$DEB") > "$INC/$DEB.sha256"
# Provenance manifest. The kit commit is "<commit>+dirty" when uncommitted changes went into
# the build, and empty when the kit is not a git checkout.
KIT_COMMIT=""
if command -v git >/dev/null && git -C "$KIT" -c safe.directory="$KIT" rev-parse HEAD >/dev/null 2>&1; then
  KIT_COMMIT=$(git -C "$KIT" -c safe.directory="$KIT" rev-parse HEAD)
  [ -z "$(git -C "$KIT" -c safe.directory="$KIT" status --porcelain --untracked-files=no)" ] || KIT_COMMIT+="+dirty"
fi
PROV_DEB=$DEB PROV_DEB_SHA256=$(cut -d' ' -f1 "$INC/$DEB.sha256") PROV_DEB_VERSION=$DEB_VERSION PROV_DEB_ARCH=$DEB_ARCH \
PROV_DIST=$DIST PROV_SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH PROV_VERSION=$VERSION PROV_URL=$URL PROV_SUMS_FILE=$SUMS \
PROV_SUMS_SHA=$SUMS_SHA PROV_TARBALL=$TARBALL PROV_TARBALL_SHA=$WANT \
PROV_PROGRAM_SHA=$(sha256sum < "$BLD/navidrome" | cut -d' ' -f1) PROV_KIT_COMMIT=$KIT_COMMIT PROV_FPR=$FPR \
  python3 -I "$KIT/lib/provenance.py" > "$INC/$DEB.provenance.json" || die "could not write the provenance manifest"
mv -f "$INC/$DEB".* "$INC/$DEB" "$WS/out/"
rmdir "$INC"

# ----------------------------------------------------------------------------- state
cp "$CHANGELOG" "$STATE/changelog"; rm -f "$CHANGELOG"
printf 'LAST_UPSTREAM=%s\nLAST_REVISION=%s\nLAST_FPR=%s\nLAST_RELEASE=%s\n' \
  "$VERSION" "$REVISION" "$FPR" "$VERSION" > "$STATE/last.env"
rm -rf "$ST"
if [ "$PRUNE" -gt 0 ]; then
  step "Pruning to the $PRUNE newest releases"
  mapfile -t OLD < <(ls -1dt "$WS"/cache/*/ 2>/dev/null | tail -n +$((PRUNE + 1)))
  for d in "${OLD[@]}"; do
    v=$(basename "$d"); echo "removing $v"
    rm -rf "$WS/cache/$v" "$WS/build/$v"-*
    rm -f "$WS/out/navidrome_$v-"*
  done
fi
step "Done"
echo "  $WS/out/$DEB"
