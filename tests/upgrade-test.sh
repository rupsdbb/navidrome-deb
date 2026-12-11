#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Upgrade of an installed, set-up Navidrome with its HTTPS site, through a signed APT
# repository, as a client sees it:
#
#   tests/upgrade-test.sh <old navidrome.deb> <new navidrome.deb> <navidrome-nginx.deb>
#
# Publishes <old> and navidrome-nginx with publish-navidrome-deb.sh into a throw-away
# repository (/srv/apt/navidrome-upgrade-test, its own apt keyring), installs both with apt,
# creates the first account, adds a song to the library, enables the site with a test
# certificate and edits navidrome.toml; then publishes <new> into the same repository and
# upgrades with apt-get. Checks the version change, that the service was restarted and runs
# the new program, that the account, the library, the edit of navidrome.toml and the site
# survive, and that the old version stays available for a rollback.
#
# TEST MACHINE ONLY: like tests/package-test.sh it purges both packages and deletes their
# data and settings; port 4533 and 127.0.0.1:8443 must be free. Needs config.env
# (MAINTAINER, and REPO_KEY or none: publish --init then makes a key and records it there).
set -u
KIT=$(cd "$(dirname "$0")/.." && pwd)
OLD=$(readlink -f "$1"); NEW=$(readlink -f "$2"); NGX=$(readlink -f "$3")
[ -f "$OLD" ] && [ -f "$NEW" ] && [ -f "$NGX" ] || { echo "usage: $0 <old navidrome.deb> <new navidrome.deb> <navidrome-nginx.deb>" >&2; exit 2; }
OLDV=$(dpkg-deb -f "$OLD" Version); NEWV=$(dpkg-deb -f "$NEW" Version)
dpkg --compare-versions "$NEWV" gt "$OLDV" || { echo "$NEWV is not newer than $OLDV" >&2; exit 2; }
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
APTI=(sudo env DEBIAN_FRONTEND=noninteractive apt-get -y -qq -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
wipe() {
  sudo systemctl stop navidrome 2>/dev/null; sudo apt-get purge -y -qq navidrome-nginx navidrome >/dev/null 2>&1 || true
  sudo rm -rf /var/lib/navidrome /opt/navidrome /etc/navidrome /etc/navidrome-nginx /etc/systemd/system/navidrome.service \
    "$R" "$SRC" "$KR"
  sudo systemctl daemon-reload
  sudo apt-get update -qq >/dev/null 2>&1 || true
}
# site PATH: the HTTPS site answers (up to 30 s: nginx applies a reload in the background)
site() { for _ in $(seq 30); do curl -fsS -k -m 10 -o /dev/null --resolve nd.test:8443:127.0.0.1 "https://nd.test:8443$1" 2>/dev/null && return 0; sleep 1; done; return 1; }
export -f site
wipe
echo "--- $OLDV from the repository"
t "publish $OLDV and navidrome-nginx (--init: repository, key, client files)" "$KIT/publish-navidrome-deb.sh" --init --repo "$R" --keyring "$KR" --url "file://$R" "$OLD" "$NGX"
t "client set up from the published navidrome.sources" sudo cp "$R/navidrome.sources" "$SRC"
t "apt update accepts the signed repository (no errors or warnings)" bash -c "! sudo apt-get update 2>&1 | grep -E '^(W|E|Err):' && apt-cache policy navidrome | grep -q 'Candidate: $OLDV'"
t "apt install navidrome navidrome-nginx gets $OLDV" bash -c "${APTI[*]} install navidrome navidrome-nginx && [ \"\$(dpkg-query -W -f='\${Version}' navidrome)\" = '$OLDV' ]"
sudo systemctl start navidrome
t "first account" bash -c "nd_up && nd_create_admin"
sudo bash -c "$(declare -f make_tone); make_tone /opt/navidrome/music 'Upgrade Test Tone'" >/dev/null 2>&1
t "a song in the library" bash -c "nd_scan && [ -n \"\$(nd_song_id 'Upgrade Test Tone')\" ]"
printf 'EnableInsightsCollector = false\n' | sudo tee -a $TOML >/dev/null
sudo systemctl restart navidrome; nd_up >/dev/null
TOML_SUM=$(sha256sum $TOML | cut -d' ' -f1)
sudo sed -i -e 's/^SERVER_NAME=.*/SERVER_NAME=nd.test/' -e 's/^LISTEN_HTTPS=.*/LISTEN_HTTPS=127.0.0.1:8443/' -e 's/^LISTEN_HTTP=.*/LISTEN_HTTP=/' /etc/navidrome-nginx/nginx.env
sudo install -d -m 0750 /etc/navidrome-nginx/tls
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj /CN=nd.test -addext subjectAltName=DNS:nd.test \
    -keyout /etc/navidrome-nginx/tls/privkey.pem -out /etc/navidrome-nginx/tls/fullchain.pem >/dev/null 2>&1
t "site enabled and serving" bash -c "sudo navidrome-nginx enable && site /app/"
PID1=$(systemctl show -P MainPID navidrome)

echo "--- upgrade to $NEWV"
t "publish $NEWV into the same repository" "$KIT/publish-navidrome-deb.sh" --repo "$R" --keyring "$KR" "$NEW"
t "apt sees $NEWV as the candidate" bash -c "sudo apt-get update -qq && apt-cache policy navidrome | grep -q 'Candidate: $NEWV'"
t "apt-get upgrade installs it" bash -c "${APTI[*]} upgrade && [ \"\$(dpkg-query -W -f='\${Version}' navidrome)\" = '$NEWV' ]"
t "  the old version stays available for a rollback" bash -c "apt-cache madison navidrome | grep -q ' $OLDV '"
t "  service restarted (new process)" bash -c "for _ in \$(seq 60); do systemctl is-active --quiet navidrome && [ \"\$(systemctl show -P MainPID navidrome)\" != '$PID1' ] && exit 0; sleep 1; done; exit 1"
want=$(dpkg-deb --fsys-tarfile "$NEW" | tar -xO ./usr/bin/navidrome | sha256sum | cut -d' ' -f1)
t "  the running navidrome is the new package's program" bash -c "[ \"\$(sudo sha256sum /proc/\$(systemctl show -P MainPID navidrome)/exe | cut -d' ' -f1)\" = '$want' ]"
t "  navidrome.toml edit kept" bash -c "[ \"\$(sha256sum $TOML | cut -d' ' -f1)\" = '$TOML_SUM' ]"
t "  account and library kept" bash -c "nd_up && test -n \"\$(nd_token \"\$ND_PASS\")\" && [ -n \"\$(nd_song_id 'Upgrade Test Tone')\" ]"
t "  still enabled" systemctl is-enabled --quiet navidrome
t "  the HTTPS site still serves it" site /app/
t "  dpkg --verify clean (but for the edited conffile)" bash -c "[ -z \"\$(dpkg --verify navidrome | grep -v ' c /etc/navidrome/navidrome.toml\$')\" ]"

wipe
printf '\n%s passed, %s failed\n' "$P" "$F"; [ "$F" = 0 ]
