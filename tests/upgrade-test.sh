#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Upgrade of an installed, set-up Navidrome through a signed APT repository, as a client
# sees it:
#
#   tests/upgrade-test.sh <old.deb> <new.deb>
#
# <old.deb> is either an older build of this kit's package or Navidrome's own .deb from its
# release (navidrome_<version>_linux_<arch>.deb, which generates its unit in
# /etc/systemd/system): the upgrade from it is the migration to this package.
#
# Publishes <old.deb> with publish-navidrome-deb.sh into a throw-away repository
# (/srv/apt/navidrome-upgrade-test, its own apt keyring), installs it with apt, creates the
# first account, adds a song, edits navidrome.toml, adds a systemd drop-in and (from this
# kit's package) enables the HTTPS site; then publishes <new.deb> into the same repository
# and upgrades with apt-get. Checks the version change, that the service runs the new
# program from the package's own unit, that the account, the library, the edit, the drop-in
# and the site survive, that the old version stays available for a rollback, and that no
# old file is left behind.
#
# TEST MACHINE ONLY: like tests/package-test.sh it purges navidrome and deletes its data and
# settings; port 4533 and 127.0.0.1:8443 must be free. Needs config.env (MAINTAINER, and
# REPO_KEY or none: publish --init then makes a key and records it there).
set -u
KIT=$(cd "$(dirname "$0")/.." && pwd)
OLD=$(readlink -f "$1"); NEW=$(readlink -f "$2")
[ -f "$OLD" ] && [ -f "$NEW" ] || { echo "usage: $0 <old.deb> <new.deb>" >&2; exit 2; }
OLDV=$(dpkg-deb -f "$OLD" Version); NEWV=$(dpkg-deb -f "$NEW" Version)
dpkg --compare-versions "$NEWV" gt "$OLDV" || { echo "$NEWV is not newer than $OLDV" >&2; exit 2; }
# Navidrome's own package has no Debian revision and no unit of its own.
UPSTREAM_OLD=0; dpkg-deb -c "$OLD" | grep -q './usr/lib/systemd/system/navidrome.service' || UPSTREAM_OLD=1
P=0 F=0
t() { local what=$1; shift; if "$@" >/dev/null 2>&1; then echo "PASS: $what"; P=$((P + 1)); else echo "FAIL: $what"; F=$((F + 1)); fi; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
chmod 0755 "$T"
# shellcheck source=nd.sh
. "$KIT/tests/nd.sh"
export -f ndc nd_up nd_create_admin nd_token sub sub_ok nd_scan nd_song_id
export ND ND_USER ND_PASS
R=/srv/apt/navidrome-upgrade-test
KR=/etc/apt/keyrings/navidrome-upgrade-test.gpg
SRC=/etc/apt/sources.list.d/navidrome-upgrade-test.sources
TOML=/etc/navidrome/navidrome.toml
DROPIN=/etc/systemd/system/navidrome.service.d/upgrade-test.conf
APTI=(sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -qq --no-install-recommends)
wipe() {
  sudo systemctl stop navidrome 2>/dev/null; sudo apt-get purge -y -qq navidrome >/dev/null 2>&1 || true
  sudo rm -rf /var/lib/navidrome /opt/navidrome /etc/navidrome /etc/default/navidrome /etc/systemd/system/navidrome.service \
    /etc/systemd/system/navidrome.service.d /etc/systemd/system/multi-user.target.wants/navidrome.service "$R" "$SRC" "$KR"
  sudo systemctl daemon-reload
  sudo apt-get update -qq >/dev/null 2>&1 || true
}
# site PATH: the HTTPS site answers (up to 30 s: nginx applies a reload in the background)
site() { for _ in $(seq 30); do curl -fsS -k -m 10 -o /dev/null --resolve nd.test:8443:127.0.0.1 "https://nd.test:8443$1" 2>/dev/null && return 0; sleep 1; done; return 1; }
export -f site
wipe
if [ "$UPSTREAM_OLD" = 1 ]; then echo "--- $OLDV (Navidrome's own .deb) from the repository"; else echo "--- $OLDV from the repository"; fi
t "publish $OLDV (--init: repository, key, client files)" "$KIT/publish-navidrome-deb.sh" --init --repo "$R" --keyring "$KR" --url "file://$R" --unchecked "$OLD"
t "client set up from the published navidrome.sources" sudo cp "$R/navidrome.sources" "$SRC"
t "apt update accepts the signed repository (no errors or warnings)" bash -c "! sudo apt-get update 2>&1 | grep -E '^(W|E|Err):' && apt-cache policy navidrome | grep -q 'Candidate: $OLDV'"
t "apt install navidrome gets $OLDV" bash -c "${APTI[*]} install navidrome && [ \"\$(dpkg-query -W -f='\${Version}' navidrome)\" = '$OLDV' ]"
if [ "$UPSTREAM_OLD" = 1 ]; then
  t "  Navidrome's package generated its unit in /etc/systemd/system" test -f /etc/systemd/system/navidrome.service
  sudo systemctl start navidrome   # (it enables the service, but does not start it)
  MUSIC=/opt/navidrome/music
else
  MUSIC=/var/lib/navidrome/music
fi
t "first account" bash -c "nd_up && nd_create_admin"
sudo bash -c "$(declare -f make_tone); make_tone $MUSIC 'Upgrade Test Tone'" >/dev/null 2>&1
t "a song in the library" bash -c "nd_scan && [ -n \"\$(nd_song_id 'Upgrade Test Tone')\" ]"
printf 'EnableInsightsCollector = false\n' | sudo tee -a $TOML >/dev/null
TOML_SUM=$(sha256sum $TOML | cut -d' ' -f1)
sudo install -d /etc/systemd/system/navidrome.service.d
printf '[Service]\nEnvironment=UPGRADE_TEST=kept\n' | sudo tee $DROPIN >/dev/null
sudo systemctl daemon-reload; sudo systemctl restart navidrome; nd_up >/dev/null
if [ "$UPSTREAM_OLD" = 0 ]; then
  sudo sed -i -e 's/^SERVER_NAME=.*/SERVER_NAME=nd.test/' -e 's/^LISTEN_HTTPS=.*/LISTEN_HTTPS=127.0.0.1:8443/' -e 's/^LISTEN_HTTP=.*/LISTEN_HTTP=/' /etc/navidrome/nginx.env
  sudo install -d -m 0750 /etc/navidrome/tls
  sudo openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj /CN=nd.test -addext subjectAltName=DNS:nd.test \
      -keyout /etc/navidrome/tls/privkey.pem -out /etc/navidrome/tls/fullchain.pem >/dev/null 2>&1
  t "site enabled and serving" bash -c "sudo navidrome-nginx enable && site /app/"
fi
PID1=$(systemctl show -P MainPID navidrome)

echo "--- upgrade to $NEWV"
t "publish $NEWV into the same repository" "$KIT/publish-navidrome-deb.sh" --repo "$R" --keyring "$KR" "$NEW"
t "apt sees $NEWV as the candidate" bash -c "sudo apt-get update -qq && apt-cache policy navidrome | grep -q 'Candidate: $NEWV'"
sudo env DEBIAN_FRONTEND=noninteractive apt-get upgrade -y > "$T/upgrade.log" 2>&1; rc=$?
t "apt-get upgrade installs it, without a question" bash -c "[ $rc = 0 ] && [ \"\$(dpkg-query -W -f='\${Version}' navidrome)\" = '$NEWV' ]"
t "  the old version stays available for a rollback" bash -c "apt-cache madison navidrome | grep -q ' $OLDV '"
t "  the service runs from the package's unit in /usr/lib/systemd/system" bash -c "[ \"\$(systemctl show -P FragmentPath navidrome)\" = /usr/lib/systemd/system/navidrome.service ]"
if [ "$UPSTREAM_OLD" = 1 ]; then
  t "  the unit Navidrome's package generated is gone, and the upgrade says so" bash -c "! test -e /etc/systemd/system/navidrome.service && grep -q 'replaced the unit' '$T/upgrade.log'"
  t "  as is its marker file" bash -c "! sudo test -e /var/lib/navidrome/.installed && ! sudo test -e /var/lib/navidrome/.package"
  t "  no conffiles of the old package left registered (navidrome.toml is the administrator's file now)" bash -c "[ -z \"\$(dpkg-query -W -f='\${Conffiles}' navidrome)\" ] && ! test -e /etc/navidrome/navidrome.toml.dpkg-upstream"
fi
t "  service restarted (new process)" bash -c "for _ in \$(seq 60); do systemctl is-active --quiet navidrome && [ \"\$(systemctl show -P MainPID navidrome)\" != '$PID1' ] && exit 0; sleep 1; done; exit 1"
want=$(dpkg-deb --fsys-tarfile "$NEW" | tar -xO ./usr/bin/navidrome | sha256sum | cut -d' ' -f1)
t "  the running navidrome is the new package's program" bash -c "for _ in \$(seq 30); do p=\$(systemctl show -P MainPID navidrome); [ \"\$p\" != 0 ] && [ \"\$(sudo sha256sum /proc/\$p/exe 2>/dev/null | cut -d' ' -f1)\" = '$want' ] && exit 0; sleep 1; done; exit 1"
t "  navidrome.toml unchanged (the administrator's edit kept)" bash -c "[ \"\$(sha256sum $TOML | cut -d' ' -f1)\" = '$TOML_SUM' ]"
t "  systemd drop-in kept and in effect" bash -c "systemctl show -P Environment navidrome | grep -q UPGRADE_TEST=kept"
t "  account and library kept" bash -c "nd_up && test -n \"\$(nd_token \"\$ND_PASS\")\" && [ -n \"\$(nd_song_id 'Upgrade Test Tone')\" ]"
t "  still enabled" systemctl is-enabled --quiet navidrome
[ "$UPSTREAM_OLD" = 1 ] || t "  the HTTPS site still serves it" site /app/
t "  dpkg --verify clean" bash -c "[ -z \"\$(dpkg --verify navidrome)\" ]"
t "  no files of the old package left behind" bash -c "[ -z \"\$(comm -23 <(dpkg-deb -c '$OLD' | awk '{print \$6}' | sed 's#^\./#/#; s#/\$##' | sort) <(dpkg-deb -c '$NEW' | awk '{print \$6}' | sed 's#^\./#/#; s#/\$##' | sort) | grep -vE '^/(etc/navidrome/navidrome.toml|opt/navidrome/music|opt/navidrome|var/lib/navidrome|etc|etc/navidrome|opt|var|var/lib)\$' | while read -r f; do [ -e \"\$f\" ] && echo \"\$f\"; done)\" ]"

wipe
printf '\n%s passed, %s failed\n' "$P" "$F"; [ "$F" = 0 ]
