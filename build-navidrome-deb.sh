#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Fetch and verify Navidrome's official Debian package, and build navidrome-nginx.
#
#   build-navidrome-deb.sh [VERSION] [options]
#
# VERSION is a Navidrome release such as 0.65.0 (default: the newest stable release on
# GitHub; pre-releases are never taken). Navidrome's own .deb is published unchanged: it is
# downloaded for one architecture (default: this machine's; amd64 or arm64) and verified, never
# rebuilt, installed or run here.
#
# Trust: the .deb must match both the release's checksums file and GitHub's own digest of the
# asset (and the checksums file its GitHub digest), and hold package navidrome of that version
# and architecture, with a program for that architecture. A release not yet listed in
# upstream-reviewed/releases stops the build for review (exit 3), as does a change of
# upstream's packaging (maintainer scripts, conffiles, the shipped navidrome.toml, control
# fields, file list); a listed release whose checksums file changed is refused.
#
# The same run builds navidrome-nginx (architecture all; this kit's own package: the nginx
# HTTPS site for Navidrome and the tool that manages it), checked with Lintian.
#
# Options:
#   --arch ARCH       architecture of Navidrome's package to fetch (amd64 or arm64)
#   --workspace DIR   work directory (default: $NAVIDROME_DEB_WORKSPACE, else WORKSPACE)
#   --message TEXT    extra changelog bullet for a new navidrome-nginx version (repeatable)
#   --no-lintian      skip the Lintian check of navidrome-nginx
#   --clean           download this release again instead of using the cache
#   --check           preflight only: download, verify and compare upstream's packaging
#   --accept-upstream after reviewing, record this release and upstream's packaging as reviewed
#   --prune N         afterwards keep only the N most recently fetched releases in the
#                     workspace (downloads and packages in out/)
#
# Versions: Navidrome's package keeps upstream's version (0.65.0). navidrome-nginx is a native
# package numbered 1.N: the same number again if nothing that goes into it changed, N+1 when
# its inputs (packaging, kit, settings) changed.
set -euo pipefail

KIT=$(cd "$(dirname "$0")" && pwd)
ORIG_ARGS=("$@")
usage() { awk 'NR > 2 { if (!/^#/) exit; sub(/^# ?/, ""); print }' "$0"; exit "${1:-0}"; }
for arg in "$@"; do case $arg in -h|--help) usage ;; esac; done
[ -f "$KIT/config.env" ] || { echo "missing $KIT/config.env: copy config.env.example to config.env and edit it" >&2; exit 2; }
# shellcheck source=config.env.example
. "$KIT/config.env"
case "${MAINTAINER:-}" in
  ""|*@example.org*) echo "set MAINTAINER in $KIT/config.env (it goes into navidrome-nginx)" >&2; exit 2 ;;
  *[!\ ]\ \<*@*\>) ;;
  *) echo "MAINTAINER in $KIT/config.env must look like \"Name <address>\", not \"$MAINTAINER\"" >&2; exit 2 ;;
esac
# NAVIDROME_RELEASES_API / NAVIDROME_DOWNLOAD_URL replace the config (tests: file:// URLs).
RELEASES_API=${NAVIDROME_RELEASES_API:-${RELEASES_API:-https://api.github.com/repos/navidrome/navidrome/releases}}
DOWNLOAD_URL=${NAVIDROME_DOWNLOAD_URL:-${DOWNLOAD_URL:-https://github.com/navidrome/navidrome/releases/download}}
RELEASES_API=${RELEASES_API%/}; DOWNLOAD_URL=${DOWNLOAD_URL%/}

VERSION=""; MESSAGES=(); LINTIAN=1; CLEAN=0; CHECK_ONLY=0; ACCEPT=0; PRUNE=0; DEB_ARCH=""
WS=${NAVIDROME_DEB_WORKSPACE:-${WORKSPACE:-$HOME/navidrome-deb-build}}
while [ $# -gt 0 ]; do
  case $1 in
    --arch) DEB_ARCH=$2; shift 2 ;;
    --workspace) WS=$2; shift 2 ;;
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
[[ $PRUNE =~ ^[0-9]+$ ]] || { echo "--prune takes a number" >&2; exit 2; }
[ -n "$DEB_ARCH" ] || DEB_ARCH=$(dpkg --print-architecture)
case $DEB_ARCH in
  amd64) ELF="x86-64" ;;
  arm64) ELF="ARM aarch64" ;;
  *) echo "unsupported architecture $DEB_ARCH (amd64 and arm64 are supported)" >&2; exit 2 ;;
esac
if [ -z "${DIST:-}" ]; then DIST=$(. /etc/os-release && echo "${VERSION_CODENAME:-}"); fi
[ -n "$DIST" ] || { echo "cannot tell the Debian release; set DIST in config.env" >&2; exit 2; }

NEED=(curl ca-certificates python3 dpkg-dev file lintian help2man)
[ "$CHECK_ONLY" = 0 ] || NEED=(curl ca-certificates python3 dpkg-dev file)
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
  exec env -i NAVIDROME_DEB_CLEAN_ENV=1 HOME="$HOME" USER="${USER:-$(id -un)}" LOGNAME="${LOGNAME:-$(id -un)}" \
    PATH=/usr/sbin:/usr/bin:/sbin:/bin LANG=C.UTF-8 TERM="${TERM:-dumb}" \
    ${NAVIDROME_DEB_WORKSPACE:+NAVIDROME_DEB_WORKSPACE="$NAVIDROME_DEB_WORKSPACE"} \
    ${NAVIDROME_RELEASES_API:+NAVIDROME_RELEASES_API="$NAVIDROME_RELEASES_API"} \
    ${NAVIDROME_DOWNLOAD_URL:+NAVIDROME_DOWNLOAD_URL="$NAVIDROME_DOWNLOAD_URL"} \
    ${GITHUB_TOKEN:+GITHUB_TOKEN="$GITHUB_TOKEN"} \
    ${SOURCE_DATE_EPOCH:+SOURCE_DATE_EPOCH="$SOURCE_DATE_EPOCH"} \
    setsid --wait bash "$KIT/$(basename "$0")" "${ORIG_ARGS[@]}"
fi
trap 'trap - INT TERM HUP; echo "interrupted; stopping all build processes" >&2; kill -TERM 0 2>/dev/null; exit 130' INT TERM HUP
# SOURCE_DATE_EPOCH from the environment dates a new navidrome-nginx changelog entry (and so
# every timestamp in that package); without it the entry gets the current time.
ENTRY_EPOCH=${SOURCE_DATE_EPOCH:-}; unset SOURCE_DATE_EPOCH
[[ -z $ENTRY_EPOCH || $ENTRY_EPOCH =~ ^[0-9]+$ ]] || { echo "SOURCE_DATE_EPOCH must be a number of seconds" >&2; exit 2; }

mkdir -p "$WS"; WS=$(cd "$WS" && pwd -P)
mkdir -p "$WS"/{cache,stage,out,state/"$DEB_ARCH",state/nginx,logs}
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
REVIEWED=$KIT/upstream-reviewed
PINS=$REVIEWED/releases
# shellcheck source=lib/releases.sh
. "$KIT/lib/releases.sh"

step "Host prerequisites"
mapfile -t missing < <(missing_packages)
[ ${#missing[@]} -eq 0 ] || die "build dependencies still missing: ${missing[*]}"
echo "Navidrome for $DEB_ARCH; navidrome-nginx for $DIST"

# ----------------------------------------------------------------------------- release
if [ -z "$VERSION" ]; then
  step "Newest stable release ($RELEASES_API)"
  VERSION=$(latest_release "$RELEASES_API") || die "cannot list the releases at $RELEASES_API (network? GitHub's rate limit?)"
  [ -n "$VERSION" ] || die "no stable release found at $RELEASES_API"
fi
valid_release "$VERSION" || die "'$VERSION' is not a stable Navidrome release (e.g. 0.65.0)"
URL=$(release_url "$DOWNLOAD_URL" "$VERSION")
ASSET=navidrome_${VERSION}_linux_$DEB_ARCH.deb
SUMS=navidrome_checksums.txt
echo "Navidrome $VERSION; $URL/"

step "Download"
DL=$WS/cache/$VERSION
[ "$CLEAN" = 0 ] || rm -rf "$DL"
mkdir -p "$DL"
# GitHub's digests and the checksums file are fetched on every build.
asset_digests "$RELEASES_API" "$VERSION" > "$DL/github-digests.part" \
  || die "cannot read GitHub's asset digests of v$VERSION from $RELEASES_API"
mv -f "$DL/github-digests.part" "$DL/github-digests"
unset GITHUB_TOKEN   # only for the API
curl -fsSL -o "$DL/$SUMS.part" "$URL/$SUMS" || die "cannot download $URL/$SUMS"
mv -f "$DL/$SUMS.part" "$DL/$SUMS"
gh_sum() { awk -v f="$1" '$2 == f { print $1 }' "$DL/github-digests"; }
sum_of() { awk -v f="$1" '$2 == f || $2 == "./" f || $2 == "*" f { print $1 }' "$DL/$SUMS"; }
SUMS_SHA=$(sha256sum < "$DL/$SUMS" | cut -d' ' -f1)
[ "$(gh_sum "$SUMS")" = "$SUMS_SHA" ] || die "$SUMS ($SUMS_SHA) does not match GitHub's digest ($(gh_sum "$SUMS"))"
WANT=$(sum_of "$ASSET")
[[ $WANT =~ ^[0-9a-f]{64}$ ]] || die "$SUMS lists no $ASSET"
[ "$(gh_sum "$ASSET")" = "$WANT" ] || die "$SUMS ($WANT) and GitHub's digest ($(gh_sum "$ASSET")) of $ASSET differ"
if [ -f "$DL/$ASSET" ] && [ "$(sha256sum < "$DL/$ASSET" | cut -d' ' -f1)" = "$WANT" ]; then
  echo "cached: $ASSET"
else
  echo "downloading $ASSET"
  curl -fsSL -o "$DL/$ASSET.part" "$URL/$ASSET" || die "cannot download $URL/$ASSET"
  [ "$(sha256sum < "$DL/$ASSET.part" | cut -d' ' -f1)" = "$WANT" ] || { rm -f "$DL/$ASSET.part"; die "$ASSET does not match $SUMS"; }
  mv -f "$DL/$ASSET.part" "$DL/$ASSET"
fi
touch "$DL"
echo "$ASSET matches $SUMS and GitHub's digest ($WANT); $SUMS matches GitHub's digest ($SUMS_SHA)"

# ----------------------------------------------------------------------------- the package
step "Upstream package"
UP=$DL/$ASSET
dpkg-deb --fsys-tarfile "$UP" >/dev/null 2>&1 || die "$ASSET does not read back completely as a .deb"
f() { dpkg-deb -f "$UP" "$1"; }
[ "$(f Package)" = navidrome ] || die "$ASSET holds package '$(f Package)', not navidrome"
[ "$(f Version)" = "$VERSION" ] || die "$ASSET holds version '$(f Version)', not $VERSION"
[ "$(f Architecture)" = "$DEB_ARCH" ] || die "$ASSET is for architecture '$(f Architecture)', not $DEB_ARCH"
PROG=$(mktemp)
dpkg-deb --fsys-tarfile "$UP" | tar -xO ./usr/bin/navidrome > "$PROG" 2>/dev/null || die "$ASSET has no /usr/bin/navidrome"
desc=$(file -b "$PROG")
[[ $desc == "ELF 64-bit LSB"*", $ELF,"* ]] || die "/usr/bin/navidrome is not a $DEB_ARCH program: $desc"
PROGRAM_SHA=$(sha256sum < "$PROG" | cut -d' ' -f1); rm -f "$PROG"
echo "package navidrome $VERSION $DEB_ARCH; /usr/bin/navidrome: ${desc%%,*}, $ELF ($PROGRAM_SHA)"
grep -E '^(Depends|Recommends|Suggests):' <(dpkg-deb -f "$UP") || true

# ----------------------------------------------------------------------------- review gate
step "Review gate"
if [ "$ACCEPT" = 1 ]; then
  touch "$PINS"
  old=$(awk -v v="$VERSION" '$1 == v { print $2 }' "$PINS")
  [ -z "$old" ] || [ "$old" = "$SUMS_SHA" ] || die "release $VERSION was reviewed with $SUMS $old, now $SUMS_SHA: refusing"
  { awk -v v="$VERSION" '$1 != v' "$PINS"; echo "$VERSION $SUMS_SHA"; } | sort_releases > "$PINS.new"; mv -f "$PINS.new" "$PINS"
  # The snapshot of upstream's packaging belongs to the newest accepted release: accepting an
  # older one (a rollback target, an upgrade baseline) must not replace it.
  if [ "$(newest_accepted "$PINS")" = "$VERSION" ]; then
    bash "$KIT/lib/drift.sh" snapshot "$UP" "$REVIEWED"
    echo "recorded release $VERSION and its packaging as reviewed in $REVIEWED (commit it)"
  else
    echo "recorded release $VERSION as reviewed in $PINS (commit it); the packaging snapshot stays that of the newest release, $(newest_accepted "$PINS")"
  fi
  # The README's release badge follows the newest accepted release (what CI builds).
  bash "$KIT/lib/badge.sh" update "$KIT" || echo "warning: could not update the README's release badge" >&2
fi
pinned=$(awk -v v="$VERSION" '$1 == v { print $2 }' "$PINS" 2>/dev/null || true)
if [ -z "$pinned" ]; then
  # Shown with the release notes: what changed in upstream's packaging since the snapshot of
  # the newest reviewed release (accepting this one records its packaging as the new snapshot).
  if [ -f "$REVIEWED/deb-scripts" ] && ! bash "$KIT/lib/drift.sh" compare "$REVIEWED" "$UP" > "$WS/logs/upstream-drift.diff"; then
    cat "$WS/logs/upstream-drift.diff"
    echo "upstream's packaging differs from the reviewed snapshot (diff above, also in $WS/logs/upstream-drift.diff): check packaging/, the tests and the README against it as well"
  fi
  review "release $VERSION is not yet reviewed. Read its release notes:
  https://github.com/navidrome/navidrome/releases/tag/v$VERSION
then run: build-navidrome-deb.sh $VERSION --accept-upstream   and commit upstream-reviewed/"
fi
[ "$pinned" = "$SUMS_SHA" ] || die "release $VERSION was reviewed with $SUMS $pinned, now $SUMS_SHA (replaced upstream): refusing"
echo "release $VERSION reviewed ($SUMS $SUMS_SHA)"
NEWEST=$(newest_accepted "$PINS")
if [ "$VERSION" != "$NEWEST" ]; then
  echo "an older accepted release (the newest is $NEWEST): the packaging comparison applies to the newest only"
elif ! bash "$KIT/lib/drift.sh" compare "$REVIEWED" "$UP" > "$WS/logs/upstream-drift.diff"; then
  cat "$WS/logs/upstream-drift.diff"
  review "upstream's packaging (maintainer scripts, conffiles, navidrome.toml, control fields or
  file list) changed since the last review (diff above, also in $WS/logs/upstream-drift.diff).
  Check packaging/, the tests and the README against it, then re-run with --accept-upstream
  and commit upstream-reviewed/."
else
  echo "upstream's packaging matches the reviewed copy"
fi
if [ "$CHECK_ONLY" = 1 ]; then step "Preflight passed (--check)"; exit 0; fi

# Kit commit for the provenance manifests ("<commit>+dirty" with uncommitted changes, empty
# outside a git checkout).
KIT_COMMIT=""
if command -v git >/dev/null && git -C "$KIT" -c safe.directory="$KIT" rev-parse HEAD >/dev/null 2>&1; then
  KIT_COMMIT=$(git -C "$KIT" -c safe.directory="$KIT" rev-parse HEAD)
  [ -z "$(git -C "$KIT" -c safe.directory="$KIT" status --porcelain --untracked-files=no)" ] || KIT_COMMIT+="+dirty"
fi

step "Navidrome's package into out/"
OUTDEB=navidrome_${VERSION}_$DEB_ARCH.deb
if [ -f "$WS/out/$OUTDEB" ] && cmp -s "$UP" "$WS/out/$OUTDEB"; then
  echo "already in out/: $OUTDEB"
else
  cp "$UP" "$WS/out/$OUTDEB.part"; mv -f "$WS/out/$OUTDEB.part" "$WS/out/$OUTDEB"
fi
PROV_PACKAGE=navidrome PROV_DEB=$OUTDEB PROV_DEB_SHA256=$WANT PROV_DEB_VERSION=$VERSION PROV_DEB_ARCH=$DEB_ARCH \
PROV_VERSION=$VERSION PROV_URL=$URL PROV_ASSET=$ASSET PROV_SUMS_FILE=$SUMS PROV_SUMS_SHA=$SUMS_SHA \
PROV_PROGRAM_SHA=$PROGRAM_SHA PROV_KIT_COMMIT=$KIT_COMMIT \
  python3 -I "$KIT/lib/provenance.py" > "$WS/out/$OUTDEB.provenance.json" || die "could not write the provenance manifest"
# Written last, once every check passed: the publish script requires it.
(cd "$WS/out" && sha256sum "$OUTDEB") > "$WS/out/$OUTDEB.sha256"
echo "  $WS/out/$OUTDEB"
# The newest release fetched for this architecture (the watcher compares against it).
LAST_UPSTREAM=""
# shellcheck source=/dev/null
[ -f "$WS/state/$DEB_ARCH/last.env" ] && . "$WS/state/$DEB_ARCH/last.env"
if [ -z "$LAST_UPSTREAM" ] || dpkg --compare-versions "$VERSION" ge "$LAST_UPSTREAM"; then
  printf 'LAST_UPSTREAM=%s\nLAST_RELEASE=%s\n' "$VERSION" "$VERSION" > "$WS/state/$DEB_ARCH/last.env"
fi

# ----------------------------------------------------------------------------- navidrome-nginx
step "navidrome-nginx: version and changelog"
NS=$WS/state/nginx
FPR=$( { echo "$DIST"
         printf '%s\n' "MAINTAINER=$MAINTAINER" "COPYRIGHT_YEARS=${COPYRIGHT_YEARS:-}"
         # (this script from its navidrome-nginx part on: the Navidrome part does not go into it)
         sed -n '/^# -* navidrome-nginx$/,$p' "$KIT/build-navidrome-deb.sh" | grep -v '^[[:space:]]*#'
         cd "$KIT" && find packaging -type f -print0 | sort -z | xargs -0 sha256sum; } | sha256sum | cut -d' ' -f1)
LAST_N=""; LAST_FPR=""
[ -f "$NS/last.env" ] && . "$NS/last.env"
if [ -z "$LAST_N" ]; then N=0
elif [ "$FPR" = "$LAST_FPR" ]; then N=$LAST_N
else N=$((LAST_N + 1)); fi
NV=1.$N
if [ ${#MESSAGES[@]} -gt 0 ] && [ "$N" = "$LAST_N" ]; then
  die "--message needs a new navidrome-nginx version, but nothing that goes into it changed since $NV"
fi
last=${LAST_N:+1.$LAST_N}
echo "navidrome-nginx $NV (inputs $FPR; last build ${last:-none})"
bullet() { printf '%s\n' "$*" | fold -s -w 74 | sed -e 's/ *$//' -e '1s/^/  * /' -e '2,$s/^/    /'; }
CHANGELOG=$(mktemp)
if [ "$N" = "$LAST_N" ]; then
  cp "$NS/changelog" "$CHANGELOG"
else
  {
    echo "navidrome-nginx ($NV) $DIST; urgency=medium"; echo
    if [ -z "$LAST_N" ]; then bullet "Initial release."
    else bullet "Changes to the packaging or the navidrome-nginx tool."; fi
    for m in "${MESSAGES[@]}"; do bullet "$m"; done
    # The entry must be dated after the one before it (Lintian rejects an entry without a new
    # date), also when SOURCE_DATE_EPOCH is older: one second after it, still deterministic.
    epoch=${ENTRY_EPOCH:-$(date +%s)}
    if [ -f "$NS/changelog" ]; then
      prev=$(dpkg-parsechangelog -l "$NS/changelog" -S Timestamp)
      [ "$epoch" -gt "$prev" ] || epoch=$((prev + 1))
    fi
    echo; echo " -- $MAINTAINER  $(if [ -n "$ENTRY_EPOCH" ]; then LC_ALL=C date -R -u -d "@$epoch"; else date -R -d "@$epoch"; fi)"
    if [ -f "$NS/changelog" ]; then echo; cat "$NS/changelog"; fi
  } > "$CHANGELOG"
fi
dpkg-parsechangelog -l "$CHANGELOG" -S Version | grep -qx "$NV" || die "changelog does not parse"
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
export TPL_NGX_VERSION=$NV TPL_MAINTAINER=$MAINTAINER TPL_COPYRIGHT_YEARS=${COPYRIGHT_YEARS:-}

step "navidrome-nginx: assembling"
ST=$WS/stage/navidrome-nginx
rm -rf "$ST"; mkdir -p "$ST/DEBIAN"
D=$ST/usr/share/doc/navidrome-nginx
install -d -m 0755 "$ST/usr/sbin" "$ST/usr/share/man/man8" "$ST/usr/share/navidrome-nginx" "$D" \
  "$ST/usr/lib/systemd/system"
install -m 0755 "$KIT/packaging/navidrome-nginx" "$ST/usr/sbin/navidrome-nginx"
for u in navidrome-tls-renew.service navidrome-tls-renew.timer; do
  install -m 0644 "$KIT/packaging/$u" "$ST/usr/lib/systemd/system/$u"
done
install -m 0644 "$KIT/packaging/nginx.env" "$KIT/packaging/nginx-site.conf.in" "$ST/usr/share/navidrome-nginx/"
install -m 0755 "$KIT"/packaging/DEBIAN/{postinst,prerm,postrm} "$ST/DEBIAN/"
subst "$KIT/packaging/doc/copyright.in" > "$D/copyright"
install -m 0644 "$KIT/packaging/doc/README.Debian" "$D/README.Debian"
gzip -9n -c "$CHANGELOG" > "$D/changelog.gz"
# Manual page from the tool's --help (runs this kit's own script, nothing from upstream).
help2man --no-info --no-discard-stderr --version-string="$NV" -s 8 \
    -n "manage the nginx HTTPS site and TLS certificate of Navidrome" "$ST/usr/sbin/navidrome-nginx" \
  | gzip -9n > "$ST/usr/share/man/man8/navidrome-nginx.8.gz" || die "help2man failed for navidrome-nginx"
zcat "$ST/usr/share/man/man8/navidrome-nginx.8.gz" | grep -q '^\.SH' || die "empty manual page"
! zcat "$ST/usr/share/man/man8/navidrome-nginx.8.gz" | grep -qF "$WS" || die "the manual page names the build directory"
find "$ST" -type d -exec chmod 0755 {} +
find "$ST" -type f ! -path "$ST/usr/sbin/*" ! -path "$ST/DEBIAN/*" -exec chmod 0644 {} +
export TPL_INSTALLED_SIZE
TPL_INSTALLED_SIZE=$(find "$ST" -path "$ST/DEBIAN" -prune -o \( -type f -printf '%s\n' -o -printf '1\n' \) | awk '{ s += int(($1 + 1023) / 1024) } END { print s }')
subst "$KIT/packaging/control.in" > "$ST/DEBIAN/control"
(cd "$ST" && find . -path ./DEBIAN -prune -o -type f -printf '%P\0' | LC_ALL=C sort -z | xargs -0 md5sum) > "$ST/DEBIAN/md5sums"
grep -E '^(Version|Installed-Size|Depends):' "$ST/DEBIAN/control"
bash -n "$ST/usr/sbin/navidrome-nginx" || die "navidrome-nginx does not parse"
if command -v systemd-analyze >/dev/null; then
  for u in navidrome-tls-renew.service navidrome-tls-renew.timer; do
    ua=$(systemd-analyze verify "$ST/usr/lib/systemd/system/$u" 2>&1 \
         | grep -v -E -e ': Command /usr/sbin/navidrome-nginx is not executable: No such file or directory$' \
                       -e ": Command 'man navidrome-nginx\\(8\\)' failed with code [0-9]+$" \
                       -e 'navidrome-tls-renew.service: Unit (is|has) .*' || true)
    if [ -n "$ua" ]; then echo "systemd-analyze verify $u (not fatal):"; sed 's/^/  /' <<<"$ua"; else echo "systemd-analyze verify: $u OK"; fi
  done
fi

step "navidrome-nginx: package"
INC=$WS/out/.incoming
rm -rf "$INC"; mkdir -p "$INC"
NDEB=navidrome-nginx_${NV}_all.deb
find "$ST" -exec touch -h -d "@$SOURCE_DATE_EPOCH" {} +
dpkg-deb --root-owner-group -Zxz --build "$ST" "$INC/$NDEB" >/dev/null
dpkg-deb --fsys-tarfile "$INC/$NDEB" >/dev/null || die "$NDEB does not read back completely"
{ echo "navidrome-nginx $NV"; echo "inputs $FPR"; echo "built $(date -R) on $DIST"; } > "$INC/$NDEB.buildinfo"
if [ "$LINTIAN" = 1 ]; then
  step "Lintian"
  rc=0; lintian -I --pedantic --tag-display-limit 0 "$INC/$NDEB" > "$INC/$NDEB.lintian" 2>&1 || rc=$?
  if [ "$rc" -gt 1 ] && ! grep -qE '^[EWIPXCO]: ' "$INC/$NDEB.lintian"; then
    tail -5 "$INC/$NDEB.lintian"; die "Lintian did not run (exit $rc); the package stays in $INC"
  fi
  if grep -qE '^[EW]: ' "$INC/$NDEB.lintian"; then
    grep -E '^[EW]: ' "$INC/$NDEB.lintian"
    cp "$INC/$NDEB.lintian" "$WS/out/"; rm -rf "$INC"
    die "Lintian reported errors/warnings (see $WS/out/$NDEB.lintian); package removed, state not updated"
  fi
  if grep -qE '^[IP]: ' "$INC/$NDEB.lintian"; then echo "Lintian: no errors or warnings; info/pedantic:"
    grep -E '^[IP]: ' "$INC/$NDEB.lintian"
  else echo "Lintian: clean (-I --pedantic)"; fi
fi
(cd "$INC" && sha256sum "$NDEB") > "$INC/$NDEB.sha256"
PROV_PACKAGE=navidrome-nginx PROV_DEB=$NDEB PROV_DEB_SHA256=$(cut -d' ' -f1 "$INC/$NDEB.sha256") PROV_DEB_VERSION=$NV \
PROV_DEB_ARCH=all PROV_DIST=$DIST PROV_SOURCE_DATE_EPOCH=$SOURCE_DATE_EPOCH PROV_KIT_COMMIT=$KIT_COMMIT PROV_FPR=$FPR \
  python3 -I "$KIT/lib/provenance.py" > "$INC/$NDEB.provenance.json" || die "could not write the provenance manifest"
mv -f "$INC/$NDEB".* "$INC/$NDEB" "$WS/out/"
rmdir "$INC"
cp "$CHANGELOG" "$NS/changelog"; rm -f "$CHANGELOG"
printf 'LAST_N=%s\nLAST_FPR=%s\n' "$N" "$FPR" > "$NS/last.env"
rm -rf "$ST"

if [ "$PRUNE" -gt 0 ]; then
  step "Pruning to the $PRUNE newest releases"
  mapfile -t OLD < <(ls -1dt "$WS"/cache/*/ 2>/dev/null | tail -n +$((PRUNE + 1)))
  for d in "${OLD[@]}"; do
    v=$(basename "$d"); echo "removing $v"
    rm -rf "$WS/cache/$v"; rm -f "$WS/out/navidrome_${v}_"*
  done
  mapfile -t OLDN < <(ls -1 "$WS"/out/navidrome-nginx_*_all.deb 2>/dev/null | sort -V | head -n -"$PRUNE")
  for o in "${OLDN[@]}"; do echo "removing $(basename "$o")"; rm -f "$o" "$o".*; done
fi
step "Done"
echo "  $WS/out/$OUTDEB"
echo "  $WS/out/$NDEB"
