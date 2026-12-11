#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Offline test of build-navidrome-deb.sh's download checks, review gate and outputs: a copy of
# the kit, a local stand-in for GitHub (releases.json and the release files behind file://
# URLs) and small stand-in Navidrome packages. No network; sudo only if build tools are missing.
#
#   tests/download-test.sh
#
# Covers: a release must match its checksums file and GitHub's digests (both ways), hold
# package navidrome of the right version and architecture with a program for it; the review
# gate (unreviewed, accepted, a checksums file changed after acceptance) and the drift check of
# upstream's packaging; the outputs (the .deb unchanged, .sha256, provenance) and the version
# of navidrome-nginx (kept when nothing changed, next one when its packaging changed).
set -u
KIT=$(cd "$(dirname "$0")/.." && pwd)
P=0 F=0 FAILS=()
pass() { echo "PASS: $*"; P=$((P + 1)); }
fail() { echo "FAIL: $*"; F=$((F + 1)); FAILS+=("$*"); }
t() { local what=$1; shift; if "$@" >/dev/null 2>&1; then pass "$what"; else fail "$what"; fi; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
ARCH=$(dpkg --print-architecture)
case $ARCH in amd64) OTHER=arm64 ;; *) OTHER=amd64 ;; esac

# ---- a copy of the kit, with an empty review state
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
export NAVIDROME_RELEASES_API=file://$T/api NAVIDROME_DOWNLOAD_URL=file://$T/dl
mkdir -p "$T/api" "$T/dl"
echo '[]' > "$T/api/releases.json"

# stand-in upstream package: navidrome_<v>_linux_<arch>.deb holding /usr/bin/navidrome (a copy
# of an ELF program of this machine), the conffile navidrome.toml and a postinst
mkup() {  # mkup VERSION ARCH [package-name] [postinst-variant] [deb-version]
  local v=$1 a=$2 p=${3:-navidrome} var=${4:-} dv=${5:-$1} d=$T/b/$1-$2
  rm -rf "$d"; mkdir -p "$d/DEBIAN" "$d/usr/bin" "$d/etc/navidrome" "$d/var/lib/navidrome"
  cp /bin/true "$d/usr/bin/navidrome"
  printf 'DataFolder = "/var/lib/navidrome"\nMusicFolder = "/opt/navidrome/music"\n' > "$d/etc/navidrome/navidrome.toml"
  printf 'Package: %s\nVersion: %s\nArchitecture: %s\nMaintainer: Upstream <u@example.invalid>\nDepends: ffmpeg\nDescription: stand-in\n test\n' \
    "$p" "$dv" "$a" > "$d/DEBIAN/control"
  echo /etc/navidrome/navidrome.toml > "$d/DEBIAN/conffiles"
  printf '#!/bin/sh\n# postinst %s\nexit 0\n' "$var" > "$d/DEBIAN/postinst"; chmod 0755 "$d/DEBIAN/postinst"
  mkdir -p "$T/dl/v$v"
  dpkg-deb --root-owner-group -b "$d" "$T/dl/v$v/navidrome_${v}_linux_$a.deb" >/dev/null
}
# release VERSION: checksums file over its .debs, and a releases.json entry with GitHub's
# digests (mode: ok | sums-digest-wrong | deb-digest-wrong)
release() {
  local v=$1 mode=${2:-ok}
  (cd "$T/dl/v$v" && sha256sum navidrome_*_linux_*.deb > navidrome_checksums.txt)
  python3 -I - "$T/api/releases.json" "$T/dl/v$v" "$v" "$mode" <<'PYEOF'
import hashlib, json, os, sys
p, d, v, mode = sys.argv[1:]
rows = [r for r in json.load(open(p)) if r["tag_name"] != "v" + v]
assets = []
for n in sorted(os.listdir(d)):
    h = hashlib.sha256(open(os.path.join(d, n), "rb").read()).hexdigest()
    if (mode == "sums-digest-wrong" and n.endswith(".txt")) or (mode == "deb-digest-wrong" and n.endswith(".deb")):
        h = "0" * 64
    assets.append({"name": n, "digest": "sha256:" + h})
rows.append({"tag_name": "v" + v, "draft": False, "prerelease": False, "assets": assets})
json.dump(rows, open(p, "w"))
PYEOF
}
B() { "$K/build-navidrome-deb.sh" "$@" --no-lintian > "$T/out" 2>&1; echo $?; }
said() { grep -q -- "$1" "$T/out"; }

echo "--- review gate"
mkup 0.1.0 "$ARCH"; mkup 0.1.0 "$OTHER"; release 0.1.0
rc=$(B 0.1.0)
t "an unreviewed release stops for review (exit 3) with its release notes link" bash -c "[ $rc = 3 ] && grep -q 'releases/tag/v0.1.0' '$T/out'"
t "  and builds nothing" bash -c "! ls '$T/ws/out/'*.deb 2>/dev/null"
rc=$(B 0.1.0 --accept-upstream)
t "--accept-upstream records the release and builds" bash -c "[ $rc = 0 ] && grep -qx \"0.1.0 \$(sha256sum < '$T/dl/v0.1.0/navidrome_checksums.txt' | cut -d' ' -f1)\" '$K/upstream-reviewed/releases'"
t "  and snapshots upstream's packaging" bash -c "for f in deb-control deb-scripts deb-conffiles deb-files navidrome.toml; do [ -s '$K/upstream-reviewed/'\$f ] || exit 1; done; grep -q '# postinst' '$K/upstream-reviewed/deb-scripts'"
t "  and updates the README's release badge" grep -q 'badge/Navidrome-v0.1.0-green' "$K/README.md"
t "the snapshot leaves out version and architecture" bash -c "! grep -qE '^(Version|Architecture):' '$K/upstream-reviewed/deb-control'"
O=$T/ws/out
t "out/ holds upstream's .deb unchanged" cmp -s "$T/dl/v0.1.0/navidrome_0.1.0_linux_$ARCH.deb" "$O/navidrome_0.1.0_$ARCH.deb"
t "  with its .sha256" bash -c "cd '$O' && sha256sum -c navidrome_0.1.0_$ARCH.deb.sha256"
t "  and a provenance manifest naming the checksums file" bash -c "python3 -I -c 'import json,sys; m=json.load(open(sys.argv[1])); assert m[\"upstream\"][\"unchanged\"] and m[\"upstream\"][\"checksums_file\"] == \"navidrome_checksums.txt\" and m[\"package\"][\"version\"] == \"0.1.0\"' '$O/navidrome_0.1.0_$ARCH.deb.provenance.json'"
t "navidrome-nginx 1.0 built (architecture all) with .sha256" bash -c "[ \"\$(dpkg-deb -f '$O/navidrome-nginx_1.0_all.deb' Version Architecture | paste -sd' ')\" = 'Version: 1.0 Architecture: all' ] && cd '$O' && sha256sum -c navidrome-nginx_1.0_all.deb.sha256"
t "  it depends on navidrome, nginx and openssl" bash -c "dpkg-deb -f '$O/navidrome-nginx_1.0_all.deb' Depends | grep -qx 'navidrome, nginx, openssl'"
h1=$(sha256sum < "$O/navidrome-nginx_1.0_all.deb")
rc=$(B 0.1.0)
t "rebuild with nothing changed: navidrome-nginx stays 1.0, byte-identical" bash -c "[ $rc = 0 ] && [ ! -e '$O/navidrome-nginx_1.1_all.deb' ] && [ \"\$(sha256sum < '$O/navidrome-nginx_1.0_all.deb')\" = '$h1' ]"
echo "# test" >> "$K/packaging/nginx.env"
rc=$(B 0.1.0)
t "a packaging change makes navidrome-nginx 1.1, with a new changelog entry" bash -c "[ $rc = 0 ] && [ -f '$O/navidrome-nginx_1.1_all.deb' ] && dpkg-deb --fsys-tarfile '$O/navidrome-nginx_1.1_all.deb' | tar -xO ./usr/share/doc/navidrome-nginx/changelog.gz | zcat | grep -c '^navidrome-nginx (' | grep -qx 2"
rc=$(B 0.1.0 --message "extra note")
t "--message without a change is refused" bash -c "[ $rc != 0 ] && grep -q 'nothing that goes into it changed' '$T/out'"
rc=$(B 0.1.0 --arch "$OTHER")
t "--arch $OTHER: the other architecture's program is refused (it is this machine's ELF)" bash -c "[ $rc != 0 ] && grep -q 'is not a $OTHER program' '$T/out'"

echo "--- checksums and GitHub's digests"
rc=$(B 0.1.0 --clean); t "(clean re-download works)" [ "$rc" = 0 ]
release 0.1.0 sums-digest-wrong
rc=$(B 0.1.0); t "a checksums file that does not match GitHub's digest is refused" bash -c "[ $rc != 0 ] && grep -q 'navidrome_checksums.txt .* does not match GitHub' '$T/out'"
release 0.1.0 deb-digest-wrong
rc=$(B 0.1.0); t "a .deb whose GitHub digest differs from the checksums file is refused" bash -c "[ $rc != 0 ] && grep -q \"and GitHub's digest .* differ\" '$T/out'"
release 0.1.0
cp "$T/dl/v0.1.0/navidrome_0.1.0_linux_$ARCH.deb" "$T/good.deb"
printf 'x' >> "$T/dl/v0.1.0/navidrome_0.1.0_linux_$ARCH.deb"
rc=$(B 0.1.0 --clean)
t "a download that does not match the checksums file is refused (checksums still the old ones)" bash -c "[ $rc != 0 ] && grep -q 'does not match' '$T/out' && ! ls '$T/ws/cache/0.1.0/'*.part 2>/dev/null"
release 0.1.0   # the release "replaced upstream": new checksums file for the changed .deb
rc=$(B 0.1.0 --clean)
t "an accepted release whose checksums file changed is refused" bash -c "[ $rc != 0 ] && grep -q 'replaced upstream' '$T/out'"
rc=$(B 0.1.0 --clean --accept-upstream)
t "  also with --accept-upstream" bash -c "[ $rc != 0 ] && grep -q 'refusing' '$T/out'"
cp "$T/good.deb" "$T/dl/v0.1.0/navidrome_0.1.0_linux_$ARCH.deb"; release 0.1.0

echo "--- package contents"
mkup 0.2.0 "$ARCH" other; release 0.2.0
rc=$(B 0.2.0); t "a .deb holding another package is refused" bash -c "[ $rc != 0 ] && grep -q \"holds package 'other'\" '$T/out'"
mkup 0.2.0 "$ARCH" navidrome "" 0.1.9; release 0.2.0
rc=$(B 0.2.0); t "a .deb holding another version is refused" bash -c "[ $rc != 0 ] && grep -q \"holds version '0.1.9'\" '$T/out'"
mkup 0.2.0 "$OTHER"; mv "$T/dl/v0.2.0/navidrome_0.2.0_linux_$OTHER.deb" "$T/dl/v0.2.0/navidrome_0.2.0_linux_$ARCH.deb"; release 0.2.0
rc=$(B 0.2.0); t "a .deb for another architecture is refused" bash -c "[ $rc != 0 ] && grep -q \"is for architecture '$OTHER'\" '$T/out'"
rc=$(B 0.2.0-rc.1); t "a pre-release version is refused" bash -c "[ $rc != 0 ] && grep -q 'not a stable Navidrome release' '$T/out'"

echo "--- upstream packaging drift"
mkup 0.2.0 "$ARCH" navidrome changed; release 0.2.0
rc=$(B 0.2.0)
t "a new release stops for review and shows its packaging change" bash -c "[ $rc = 3 ] && grep -q '^+# postinst changed' '$T/out' && grep -q 'differs from the reviewed snapshot' '$T/out'"
rc=$(B 0.2.0 --accept-upstream)
t "accepting it records the new snapshot and builds" bash -c "[ $rc = 0 ] && grep -q '# postinst changed' '$K/upstream-reviewed/deb-scripts' && [ -f '$O/navidrome_0.2.0_$ARCH.deb' ]"
t "  the badge names the newest release" grep -q 'badge/Navidrome-v0.2.0-green' "$K/README.md"
rc=$(B 0.1.0)
t "an older accepted release still builds (no packaging comparison for it)" bash -c "[ $rc = 0 ] && grep -q 'applies to the newest only' '$T/out'"
t "  and the watcher's state keeps the newest release" grep -qx 'LAST_UPSTREAM=0.2.0' "$T/ws/state/$ARCH/last.env"
sed -i 's/postinst changed/postinst edited by hand/' "$K/upstream-reviewed/deb-scripts"
rc=$(B 0.2.0)
t "a snapshot that no longer matches the accepted newest release stops the build" bash -c "[ $rc = 3 ] && grep -q 'changed since the last review' '$T/out'"
rc=$(B 0.2.0 --check)
t "--check stops there too (exit 3)" [ "$rc" = 3 ]

printf '\n%s passed, %s failed\n' "$P" "$F"
for f in "${FAILS[@]}"; do echo "  FAILED: $f"; done
[ "$F" = 0 ]
