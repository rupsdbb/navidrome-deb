#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Offline test of build-navidrome-deb.sh's download checks, review gate, drift check and the
# package it assembles: a copy of the kit, a local stand-in for GitHub (releases.json and the
# release files behind file:// URLs) and small stand-in release tarballs whose "navidrome" is
# a copy of an ELF program of this machine. NAVIDROME_DEB_TEST_NO_RUN=1: the build never runs
# it (no version check, smoke test or generated manual page). No network; sudo only if build
# tools are missing.
#
#   tests/download-test.sh
set -u
KIT=$(cd "$(dirname "$0")/.." && pwd)
P=0 F=0 FAILS=()
pass() { echo "PASS: $*"; P=$((P + 1)); }
fail() { echo "FAIL: $*"; F=$((F + 1)); FAILS+=("$*"); }
t() { local what=$1; shift; if "$@" >/dev/null 2>&1; then pass "$what"; else fail "$what"; fi; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
ARCH=$(dpkg --print-architecture)

K=$T/kit
mkdir -p "$K"
(cd "$KIT" && tar --exclude=./.git --exclude=./config.env -cf - .) | tar -xf - -C "$K"
rm -f "$K"/upstream-reviewed/*
cat > "$K/config.env" <<EOT
MAINTAINER="Download Test <test@example.invalid>"
DIST=trixie
COPYRIGHT_YEARS=2026
WORKSPACE=$T/ws
EOT
export NAVIDROME_RELEASES_API=file://$T/api NAVIDROME_DOWNLOAD_URL=file://$T/dl NAVIDROME_DEB_TEST_NO_RUN=1
mkdir -p "$T/api" "$T/dl"
echo '[]' > "$T/api/releases.json"

# mkrel VERSION [variant]: navidrome_<v>_linux_<arch>.tar.gz (navidrome, LICENSE, README.md)
mkrel() {
  local v=$1 var=${2:-} d=$T/src/$1
  rm -rf "$d"; mkdir -p "$d"
  case $var in
    not-elf) printf '#!/bin/sh\necho navidrome\n' > "$d/navidrome" ;;
    no-program) : ;;
    *) cp /bin/true "$d/navidrome" ;;
  esac
  [ ! -e "$d/navidrome" ] || chmod 0755 "$d/navidrome"
  printf 'GNU GENERAL PUBLIC LICENSE\nVersion 3%s\n' "$([ "$var" = licence ] && echo ' (changed)')" > "$d/LICENSE"
  echo "Navidrome $v$([ "$var" = other ] && echo ' (rebuilt)')" > "$d/README.md"
  mkdir -p "$T/dl/v$v"
  tar -czf "$T/dl/v$v/navidrome_${v}_linux_$ARCH.tar.gz" -C "$d" .
}
# release VERSION [mode]: checksums file and a releases.json entry with GitHub's digests
# (mode: ok | sums-digest-wrong | tarball-digest-wrong)
release() {
  local v=$1 mode=${2:-ok}
  (cd "$T/dl/v$v" && sha256sum navidrome_*_linux_*.tar.gz > navidrome_checksums.txt)
  python3 -I - "$T/api/releases.json" "$T/dl/v$v" "$v" "$mode" <<'PYEOF'
import hashlib, json, os, sys
p, d, v, mode = sys.argv[1:]
rows = [r for r in json.load(open(p)) if r["tag_name"] != "v" + v]
assets = []
for n in sorted(os.listdir(d)):
    h = hashlib.sha256(open(os.path.join(d, n), "rb").read()).hexdigest()
    if (mode == "sums-digest-wrong" and n.endswith(".txt")) or (mode == "tarball-digest-wrong" and n.endswith(".tar.gz")):
        h = "0" * 64
    assets.append({"name": n, "digest": "sha256:" + h})
rows.append({"tag_name": "v" + v, "draft": False, "prerelease": False, "assets": assets})
json.dump(rows, open(p, "w"))
PYEOF
}
B() { "$K/build-navidrome-deb.sh" "$@" --no-lintian > "$T/out" 2>&1; echo $?; }
O=$T/ws/out
fields() { dpkg-deb -f "$1" "${@:2}" | paste -sd' '; }

echo "--- review gate"
mkrel 0.1.0; release 0.1.0
rc=$(B 0.1.0)
t "an unreviewed release stops for review (exit 3) with its release notes link" bash -c "[ $rc = 3 ] && grep -q 'releases/tag/v0.1.0' '$T/out'"
t "  and builds nothing" bash -c "! ls '$O/'*.deb 2>/dev/null"
rc=$(B 0.1.0 --accept-upstream)
t "--accept-upstream records the release and builds" bash -c "[ $rc = 0 ] && grep -qx \"0.1.0 \$(sha256sum < '$T/dl/v0.1.0/navidrome_checksums.txt' | cut -d' ' -f1)\" '$K/upstream-reviewed/releases'"
t "  and snapshots the licence, the file list and the options" bash -c "for f in LICENSE release-files help-output; do [ -s '$K/upstream-reviewed/'\$f ] || exit 1; done; grep -qx navidrome '$K/upstream-reviewed/release-files'"
t "  and updates the README's release badge" grep -q 'badge/Navidrome-v0.1.0-green' "$K/README.md"
DEB=$O/navidrome_0.1.0-1_$ARCH.deb
t "package navidrome 0.1.0-1 for $ARCH, with .sha256" bash -c "[ -f '$DEB' ] && cd '$O' && sha256sum -c navidrome_0.1.0-1_$ARCH.deb.sha256"
t "  depends on adduser, ffmpeg and the program's libraries (dpkg-shlibdeps)" bash -c "dpkg-deb -f '$DEB' Depends | grep -qE '^adduser, ffmpeg, libc6 \\(>= [0-9.]+\\)'"
c=$(dpkg-deb -c "$DEB" | awk '{print $6}')
t "  the program is /usr/bin/navidrome, the release's file unchanged" bash -c "dpkg-deb --fsys-tarfile '$DEB' | tar -xO ./usr/bin/navidrome | cmp -s - /bin/true"
t "  the unit is in /usr/lib/systemd/system, not /etc" bash -c "grep -qx './usr/lib/systemd/system/navidrome.service' <<<'$c' && ! grep -q '^./etc/' <<<'$c'"
t "  the nginx tool, its template and the renewal timer" bash -c "grep -qx './usr/sbin/navidrome-nginx' <<<'$c' && grep -qx './usr/share/navidrome/nginx-site.conf.in' <<<'$c' && grep -qx './usr/lib/systemd/system/navidrome-tls-renew.timer' <<<'$c'"
t "  default settings in /usr/share/navidrome, no conffiles" bash -c "grep -qx './usr/share/navidrome/navidrome.toml' <<<'$c' && ! dpkg-deb -I '$DEB' conffiles >/dev/null 2>&1"
t "  upstream README and the Debian changelog" bash -c "grep -qx './usr/share/doc/navidrome/README.md.gz' <<<'$c' && grep -qx './usr/share/doc/navidrome/changelog.Debian.gz' <<<'$c'"
t "  provenance manifest" bash -c "python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); assert m[\"package\"][\"version\"] == \"0.1.0-1\" and m[\"upstream\"][\"tarball\"][\"name\"].endswith(\".tar.gz\")' '$DEB.provenance.json'"
h1=$(sha256sum < "$DEB")
rc=$(B 0.1.0)
t "rebuild with nothing changed: the same revision, byte-identical" bash -c "[ $rc = 0 ] && [ ! -e '$O/navidrome_0.1.0-2_$ARCH.deb' ] && [ \"\$(sha256sum < '$DEB')\" = '$h1' ]"
echo "# test" >> "$K/packaging/nginx.env"
rc=$(B 0.1.0)
t "a packaging change makes revision 2, with a new changelog entry" bash -c "[ $rc = 0 ] && [ -f '$O/navidrome_0.1.0-2_$ARCH.deb' ] && dpkg-deb --fsys-tarfile '$O/navidrome_0.1.0-2_$ARCH.deb' | tar -xO ./usr/share/doc/navidrome/changelog.Debian.gz | zcat | grep -c '^navidrome (' | grep -qx 2"
rc=$(B 0.1.0 --message "extra note")
t "--message without a change is refused" bash -c "[ $rc != 0 ] && grep -q 'nothing changed since' '$T/out'"

# state of an older layout of the kit (no Debian revision) is ignored, not taken for a build
W2=$T/ws-layout; mkdir -p "$W2/state/$ARCH"; printf 'LAST_UPSTREAM=0.1.0\nLAST_RELEASE=0.1.0\n' > "$W2/state/$ARCH/last.env"
rc=$(B 0.1.0 --workspace "$W2")
t "state from an older kit layout is ignored: a clean initial entry, no dpkg error" bash -c "[ $rc = 0 ] && grep -q 'older layout of this kit' '$T/out' && ! grep -q 'bad syntax' '$T/out' && dpkg-deb --fsys-tarfile '$W2/out/navidrome_0.1.0-1_$ARCH.deb' | tar -xO ./usr/share/doc/navidrome/changelog.Debian.gz | zcat | grep -q 'Initial package'"

echo "--- checksums and GitHub's digests"
release 0.1.0 sums-digest-wrong
rc=$(B 0.1.0); t "a checksums file that does not match GitHub's digest is refused" bash -c "[ $rc != 0 ] && grep -q 'navidrome_checksums.txt .* does not match GitHub' '$T/out'"
release 0.1.0 tarball-digest-wrong
rc=$(B 0.1.0); t "a tarball whose GitHub digest differs from the checksums file is refused" bash -c "[ $rc != 0 ] && grep -q \"and GitHub's digest .* differ\" '$T/out'"
release 0.1.0
cp "$T/dl/v0.1.0/navidrome_0.1.0_linux_$ARCH.tar.gz" "$T/good.tar.gz"
printf 'x' >> "$T/dl/v0.1.0/navidrome_0.1.0_linux_$ARCH.tar.gz"
rc=$(B 0.1.0 --clean)
t "a download that does not match the checksums file is refused, no partial file kept" bash -c "[ $rc != 0 ] && grep -q 'does not match' '$T/out' && ! ls '$T/ws/cache/0.1.0/'*.part 2>/dev/null"
mkrel 0.1.0 other; release 0.1.0   # "replaced upstream": another valid tarball, a new checksums file
rc=$(B 0.1.0 --clean)
t "an accepted release whose checksums file changed is refused" bash -c "[ $rc != 0 ] && grep -q 'replaced upstream' '$T/out'"
rc=$(B 0.1.0 --clean --accept-upstream)
t "  also with --accept-upstream" bash -c "[ $rc != 0 ] && grep -q 'refusing' '$T/out'"
cp "$T/good.tar.gz" "$T/dl/v0.1.0/navidrome_0.1.0_linux_$ARCH.tar.gz"; release 0.1.0

echo "--- tarball contents"
mkrel 0.2.0 not-elf; release 0.2.0
rc=$(B 0.2.0); t "a program that is not an ELF program of this architecture is refused" bash -c "[ $rc != 0 ] && grep -q 'is not a $ARCH program' '$T/out'"
mkrel 0.2.0 no-program; release 0.2.0
rc=$(B 0.2.0 --clean); t "a tarball without the program is refused" bash -c "[ $rc != 0 ] && grep -q 'has no navidrome program' '$T/out'"
rc=$(B 0.2.0-rc.1); t "a pre-release version is refused" bash -c "[ $rc != 0 ] && grep -q 'not a stable Navidrome release' '$T/out'"

echo "--- upstream file drift"
mkrel 0.2.0 licence; release 0.2.0
rc=$(B 0.2.0 --clean)
t "a new release stops for review and shows its licence change" bash -c "[ $rc = 3 ] && grep -q '^+Version 3 (changed)' '$T/out' && grep -q 'differ from the reviewed snapshot' '$T/out'"
rc=$(B 0.2.0 --accept-upstream)
t "accepting it records the new snapshot and builds" bash -c "[ $rc = 0 ] && grep -q 'changed' '$K/upstream-reviewed/LICENSE' && [ -f '$O/navidrome_0.2.0-1_$ARCH.deb' ]"
t "  the badge names the newest release" grep -q 'badge/Navidrome-v0.2.0-green' "$K/README.md"
rc=$(B 0.1.0 --workspace "$T/ws-old")
t "an older accepted release builds in another workspace (no comparison for it)" bash -c "[ $rc = 0 ] && grep -q 'applies to the newest only' '$T/out'"
rc=$(B 0.1.0)
t "  but not in the workspace that built a newer one" bash -c "[ $rc != 0 ] && grep -q 'older than the last build' '$T/out'"
sed -i 's/(changed)/(edited by hand)/' "$K/upstream-reviewed/LICENSE"
rc=$(B 0.2.0)
t "a snapshot that no longer matches the newest accepted release stops the build" bash -c "[ $rc = 3 ] && grep -q 'changed since the last' '$T/out'"
rc=$(B 0.2.0 --check)
t "--check stops there too (exit 3)" [ "$rc" = 3 ]

printf '\n%s passed, %s failed\n' "$P" "$F"
for f in "${FAILS[@]}"; do echo "  FAILED: $f"; done
[ "$F" = 0 ]
