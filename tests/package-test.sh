#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Lifecycle test of the installed navidrome package: maintainer scripts, the service (unit in
# /usr/lib/systemd/system, sandbox, no capabilities), settings written once, the first
# account, a library scan, streaming and transcoding, reinstall, the nginx HTTPS site
# (refusals, forwarding to Navidrome's address from navidrome.toml or /etc/default/navidrome,
# streams and server-sent events through nginx, HSTS, redirect, a foreign site file),
# setup-tls and renewal (the pair switched in one step, failures that keep it, the lock,
# leftovers of an interrupted run, the older flat layout, intermediate CAs), remove and purge.
#
#   tests/package-test.sh <navidrome_*.deb for this machine>
#
# TEST MACHINE ONLY: it installs, reinstalls, removes and purges the package and deletes
# /var/lib/navidrome, /etc/navidrome and /etc/default/navidrome at the start and the end, and
# the navidrome user at the start.
# Port 4533 must be free; the nginx site uses 127.0.0.1:8443/8080. Needs: sudo without a
# password (or root), curl, python3, openssl, ss, nginx; ffmpeg comes in as a dependency.
set -u
KIT=$(cd "$(dirname "$0")/.." && pwd)
DEB=$(readlink -f "${1:?usage: $0 <navidrome_*.deb>}")
P=0 F=0 FAILS=()
pass() { echo "PASS: $*"; P=$((P + 1)); }
fail() { echo "FAIL: $*"; F=$((F + 1)); FAILS+=("$*"); }
t() { local what=$1; shift; if "$@" >/dev/null 2>&1; then pass "$what"; else fail "$what"; fi; }
section() { printf '\n########## %s\n' "$*"; }
T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
chmod 0755 "$T"
# shellcheck source=nd.sh
. "$KIT/tests/nd.sh"
export -f ndc nd_up nd_create_admin nd_token sub sub_ok nd_scan nd_song_id
export ND ND_USER ND_PASS
TOML=/etc/navidrome/navidrome.toml
MUSIC=/var/lib/navidrome/music
pid() { systemctl show -P MainPID navidrome; }
wipe() {
  sudo systemctl stop navidrome 2>/dev/null
  sudo apt-get purge -y navidrome >/dev/null 2>&1
  sudo rm -rf /var/lib/navidrome /etc/navidrome /etc/default/navidrome /etc/systemd/system/navidrome.service \
    /etc/systemd/system/navidrome.service.d /root/nd-test-ca
  sudo systemctl daemon-reload
}
v=$(dpkg-deb -f "$DEB" Version)

section "0. Test machine"
t "port 4533 is free" bash -c "! ss -Hlnt | awk '{print \$4}' | grep -qE ':4533\$'"
t "ports 127.0.0.1:8443 and :8080 are free (the nginx site test)" bash -c "! ss -Hlnt | awk '{print \$4}' | grep -qE '^(127\.0\.0\.1|0\.0\.0\.0|\*|\[::\]):(8443|8080)\$'"
wipe
# A fresh machine: no navidrome user yet (one left by earlier tests or Navidrome's own .deb
# would be kept by the package as it is).
! getent passwd navidrome >/dev/null || sudo userdel navidrome
t "no renewal timer enabled before the test" bash -c "! test -L /etc/systemd/system/timers.target.wants/navidrome-tls-renew.timer"

section "1. Fresh install"
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$DEB" > "$T/install.log" 2>&1; rc=$?
t "apt installs navidrome $v (with ffmpeg)" bash -c "[ $rc = 0 ] && [ \"\$(dpkg-query -W -f='\${Version}' navidrome)\" = '$v' ] && command -v ffmpeg"
t "  and says what to do first" grep -q 'create the first (administrator) account' "$T/install.log"
t "system user navidrome (no shell)" bash -c "getent passwd navidrome | grep -q ':/var/lib/navidrome:/usr/sbin/nologin\$'"
t "the unit is the package's, in /usr/lib/systemd/system (owned by dpkg)" bash -c "[ \"\$(systemctl show -P FragmentPath navidrome)\" = /usr/lib/systemd/system/navidrome.service ] && dpkg -S /usr/lib/systemd/system/navidrome.service | grep -q '^navidrome:' && ! test -e /etc/systemd/system/navidrome.service"
t "service enabled" systemctl is-enabled --quiet navidrome
t "  and started by the installation" bash -c "for _ in \$(seq 30); do systemctl is-active --quiet navidrome && exit 0; sleep 1; done; exit 1"
# (read from the running process, retried: right after start Navidrome may still be restarting)
t "runs as navidrome, not root" bash -c "u=\$(id -u navidrome); for _ in \$(seq 30); do p=\$(systemctl show -P MainPID navidrome); [ \"\$p\" != 0 ] && [ \"\$(awk '/^Uid:/ { print \$2 }' /proc/\$p/status 2>/dev/null)\" = \"\$u\" ] && exit 0; sleep 1; done; exit 1"
t "with --configfile /etc/navidrome/navidrome.toml" bash -c "for _ in \$(seq 30); do p=\$(systemctl show -P MainPID navidrome); [ \"\$p\" != 0 ] && tr '\0' ' ' < /proc/\$p/cmdline 2>/dev/null | grep -q -- '--configfile /etc/navidrome/navidrome.toml' && exit 0; sleep 1; done; exit 1"
t "no capabilities; sandbox: ProtectSystem=strict, NoNewPrivileges" bash -c "[ -z \"\$(systemctl show -P CapabilityBoundingSet navidrome)\" ] && [ \"\$(systemctl show -P ProtectSystem navidrome)\" = strict ] && [ \"\$(systemctl show -P NoNewPrivileges navidrome)\" = yes ]"
t "settings written once: navidrome.toml, /etc/default/navidrome, nginx.env, not conffiles" bash -c "cmp -s $TOML /usr/share/navidrome/navidrome.toml && cmp -s /etc/default/navidrome /usr/share/navidrome/navidrome.default && test -f /etc/navidrome/nginx.env && ! dpkg-query -W -f='\${Conffiles}' navidrome | grep -q ."
t "data folder /var/lib/navidrome 0750 navidrome, with music/" bash -c "[ \"\$(sudo stat -c '%a %U' /var/lib/navidrome)\" = '750 navidrome' ] && sudo test -d $MUSIC"
t "manual pages installed" bash -c "[ -f /usr/share/man/man1/navidrome.1.gz ] && [ -f /usr/share/man/man8/navidrome-nginx.8.gz ]"
t "navidrome --version reports ${v%-*}" bash -c "/usr/bin/navidrome --version | grep -q '^${v%-*} '"
t "dpkg --verify clean" bash -c "[ -z \"\$(dpkg --verify navidrome)\" ]"
t "web interface answers on 4533" nd_up
t "  on all addresses (upstream's default)" bash -c "ss -Hlnt | awk '{print \$4}' | grep -qE '^(0\.0\.0\.0|\*|\[::\]):4533\$'"
t "the database is written in the data folder (the sandbox allows it)" bash -c "for _ in \$(seq 20); do sudo test -s /var/lib/navidrome/navidrome.db && exit 0; sleep 1; done; exit 1"
t "the renewal timer is known but not enabled; the nginx site is off" bash -c "systemctl list-unit-files navidrome-tls-renew.timer | grep -q navidrome-tls-renew.timer && ! systemctl is-enabled navidrome-tls-renew.timer && ! test -e /etc/nginx/sites-enabled/navidrome"

section "2. First account, library, streaming"
t "the first account is created" nd_create_admin
t "  a second createAdmin is refused" bash -c "! ND_USER=evil nd_create_admin"
TOKEN=$(nd_token "$ND_PASS" 2>/dev/null)
t "login gives a token" test -n "$TOKEN"
t "a wrong password is refused" bash -c "! nd_token wrong"
t "Subsonic API: ping" sub_ok ping
sudo bash -c "$(declare -f make_tone); make_tone $MUSIC 'Package Test Tone'" >/dev/null 2>&1
t "a library scan finds a new song" bash -c "nd_scan && [ -n \"\$(nd_song_id 'Package Test Tone')\" ]"
SID=$(nd_song_id 'Package Test Tone')
t "stream: the original file" bash -c "ndc -f -o '$T/orig' \"\$ND/rest/stream.view?u=\$ND_USER&p=\$ND_PASS&v=1.16.1&c=t&id=$SID\" && sudo cmp -s '$T/orig' '$MUSIC/Test Artist/Test Album/Package Test Tone.mp3'"
t "stream: transcoded to Opus (ffmpeg, run by the sandboxed service)" bash -c "ndc -f -D '$T/h' -o '$T/opus' \"\$ND/rest/stream.view?u=\$ND_USER&p=\$ND_PASS&v=1.16.1&c=t&id=$SID&format=opus&maxBitRate=96\" && grep -qi '^content-type: audio/ogg' '$T/h' && [ \$(stat -c %s '$T/opus') -gt 10000 ]"

section "3. Reinstall"
p1=$(pid)
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --reinstall "$DEB" > "$T/reinstall.log" 2>&1; rc=$?
t "reinstall" [ "$rc" = 0 ]
t "  restarts the enabled service" bash -c "for _ in \$(seq 30); do systemctl is-active --quiet navidrome && [ \"\$(systemctl show -P MainPID navidrome)\" != '$p1' ] && exit 0; sleep 1; done; exit 1"
t "  keeps the account and the library" bash -c "nd_up && sub_ok ping && [ -n \"\$(nd_song_id 'Package Test Tone')\" ]"
t "  no first-start message on an upgrade" bash -c "! grep -q 'create the first' '$T/reinstall.log'"
sudo systemctl disable --now navidrome >/dev/null 2>&1
sudo dpkg -i "$DEB" >/dev/null 2>&1
t "reinstall while disabled leaves it stopped and disabled" bash -c "! systemctl is-active --quiet navidrome && ! systemctl is-enabled --quiet navidrome"
sudo systemctl enable --now navidrome >/dev/null 2>&1; nd_up >/dev/null

section "4. The nginx site"
NG=/etc/navidrome/nginx.env
t "enable refuses without SERVER_NAME" bash -c "! sudo navidrome-nginx enable && ! test -e /etc/nginx/sites-available/navidrome"
sudo sed -i -e 's/^SERVER_NAME=.*/SERVER_NAME=nd.test/' -e 's/^LISTEN_HTTPS=.*/LISTEN_HTTPS=127.0.0.1:8443/' \
    -e 's/^LISTEN_HTTP=.*/LISTEN_HTTP=127.0.0.1:8080/' $NG
t "enable refuses without a certificate" bash -c "! sudo navidrome-nginx enable && ! test -e /etc/nginx/sites-enabled/navidrome"
sudo install -d -m 0750 /etc/navidrome/tls
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj /CN=other.test -addext subjectAltName=DNS:other.test \
    -keyout /etc/navidrome/tls/privkey.pem -out /etc/navidrome/tls/fullchain.pem >/dev/null 2>&1
t "enable refuses a certificate for another name" bash -c "! sudo navidrome-nginx enable && ! test -e /etc/nginx/sites-enabled/navidrome"
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj /CN=nd.test -addext subjectAltName=DNS:nd.test \
    -keyout /etc/navidrome/tls/privkey.pem -out /etc/navidrome/tls/fullchain.pem >/dev/null 2>&1
sudo navidrome-nginx enable > "$T/enable.log" 2>&1; rc=$?
t "enable with a matching certificate" [ "$rc" = 0 ]
t "  forwards to 127.0.0.1:4533 (Navidrome's default all-addresses, reached locally)" grep -q 'proxy_pass http://127.0.0.1:4533;' /etc/nginx/sites-available/navidrome
t "  and notes that Navidrome is reachable without TLS" grep -q 'also reachable without TLS on port 4533' "$T/enable.log"
t "  no buffering of responses or requests" bash -c "grep -q 'proxy_buffering off;' /etc/nginx/sites-available/navidrome && grep -q 'proxy_request_buffering off;' /etc/nginx/sites-available/navidrome"
hs() { ND=https://nd.test:8443 ND_CURL="-k --resolve nd.test:8443:127.0.0.1" bash -c "ND_CURL=(\$ND_CURL); $*"; }
# (the first check after enable: nginx may still be finishing its reload)
t "HTTPS: the web interface" hs 'for _ in 1 2 3 4 5; do ndc -f -o /dev/null "$ND/app/" && exit 0; sleep 1; done; exit 1'
t "HTTPS: Subsonic API ping" hs 'sub_ok ping'
t "HTTPS: login through the site" hs 'test -n "$(nd_token "$ND_PASS")"'
t "HTTPS: a transcoded stream" bash -c "curl -fsS -k -m 30 --resolve nd.test:8443:127.0.0.1 -o '$T/opus2' \"https://nd.test:8443/rest/stream.view?u=$ND_USER&p=$ND_PASS&v=1.16.1&c=t&id=$SID&format=opus\" && [ \$(stat -c %s '$T/opus2') -gt 10000 ]"
TOKEN=$(nd_token "$ND_PASS" 2>/dev/null)
timeout 8 curl -sS -N -k --resolve nd.test:8443:127.0.0.1 -H "x-nd-authorization: Bearer $TOKEN" \
  "https://nd.test:8443/api/events?jwt=$TOKEN" > "$T/events" 2>/dev/null
t "HTTPS: server-sent events arrive while the stream stays open" grep -q '^event:\|^data:\|^:' "$T/events"
t "HSTS header sent" bash -c "curl -sS -k -D - -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ | grep -qi '^strict-transport-security: max-age=31536000'"
t "HTTP redirects to HTTPS, on the HTTPS server's port" bash -c "curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' --resolve nd.test:8080:127.0.0.1 http://nd.test:8080/x | grep -qx '301 https://nd.test:8443/x'"

# Navidrome's address from navidrome.toml, then from the service's environment file
sudo sed -i '/^Address\|^Port/d' $TOML; printf 'Address = "127.0.0.1"\nPort = 4600\n' | sudo tee -a $TOML >/dev/null
sudo systemctl restart navidrome
sudo navidrome-nginx enable > "$T/enable2.log" 2>&1; rc=$?
t "Address/Port in navidrome.toml: forwards to 127.0.0.1:4600" bash -c "[ $rc = 0 ] && grep -q 'proxy_pass http://127.0.0.1:4600;' /etc/nginx/sites-available/navidrome"
t "  without the all-addresses note" bash -c "! grep -q 'without TLS' '$T/enable2.log'"
t "  and the site reaches Navidrome there" bash -c "for _ in \$(seq 30); do curl -fsS -k -m 5 -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ && exit 0; sleep 1; done; exit 1"
t "  Navidrome no longer listens on all addresses" bash -c "! ss -Hlnt | awk '{print \$4}' | grep -qE '^(0\.0\.0\.0|\*|\[::\]):(4533|4600)\$'"
echo 'ND_PORT=4601' | sudo tee -a /etc/default/navidrome >/dev/null
sudo systemctl restart navidrome
sudo navidrome-nginx enable >/dev/null 2>&1; rc=$?
t "ND_PORT in /etc/default/navidrome takes precedence (as for Navidrome)" bash -c "[ $rc = 0 ] && grep -q 'proxy_pass http://127.0.0.1:4601;' /etc/nginx/sites-available/navidrome && for _ in \$(seq 30); do curl -fsS -k -m 5 -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ && exit 0; sleep 1; done; exit 1"
sudo sed -i '/^ND_PORT=/d' /etc/default/navidrome; sudo systemctl restart navidrome
sudo navidrome-nginx enable >/dev/null 2>&1
t "back on 4600 without ND_PORT" bash -c "grep -q 'proxy_pass http://127.0.0.1:4600;' /etc/nginx/sites-available/navidrome && for _ in \$(seq 30); do curl -fsS -k -m 5 -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ && exit 0; sleep 1; done; exit 1"

sudo sed -i 's/^HSTS_MAX_AGE=.*/HSTS_MAX_AGE=bad/' $NG
cp_site=$(cat /etc/nginx/sites-available/navidrome)
t "invalid settings refused, site unchanged" bash -c "! sudo navidrome-nginx enable && [ \"\$(cat /etc/nginx/sites-available/navidrome)\" = \"\$0\" ]" "$cp_site"
sudo sed -i 's/^HSTS_MAX_AGE=.*/HSTS_MAX_AGE=31536000/' $NG
sudo sed -i 's/^MAX_BODY=.*/MAX_BODY=1g;evil/' $NG
t "MAX_BODY is validated" bash -c "! sudo navidrome-nginx enable"
sudo sed -i 's/^MAX_BODY=.*/MAX_BODY=50m/' $NG
sudo apt-get install -y --reinstall "$DEB" >/dev/null 2>&1
t "reinstall keeps the site enabled and working" bash -c "for _ in \$(seq 20); do curl -fsS -k -m 5 -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ && exit 0; sleep 1; done; exit 1"
t "status reports enabled and the upstream" bash -c "sudo navidrome-nginx status | grep -q '^enabled' && sudo navidrome-nginx status | grep -q 'upstream 127.0.0.1:4600'"
t "as another user: says to run as root" bash -c "sudo -u nobody /usr/sbin/navidrome-nginx status 2>&1 | grep -q 'run as root: sudo navidrome-nginx status'"
sudo navidrome-nginx disable >/dev/null 2>&1
t "disable removes the link and the site stops answering" bash -c "! test -e /etc/nginx/sites-enabled/navidrome && for i in \$(seq 10); do curl -fsS -k -m 3 -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ 2>/dev/null || exit 0; sleep 1; done; exit 1"
sudo navidrome-nginx enable >/dev/null 2>&1
sudo mv /etc/nginx/sites-available/navidrome "$T/ours"; echo "# someone else's" | sudo tee /etc/nginx/sites-available/navidrome >/dev/null
t "enable refuses to overwrite a foreign site file" bash -c "! sudo navidrome-nginx enable && grep -qx \"# someone else's\" /etc/nginx/sites-available/navidrome"
sudo mv -f "$T/ours" /etc/nginx/sites-available/navidrome
sudo navidrome-nginx disable >/dev/null 2>&1
sudo rm -rf /etc/navidrome/tls   # test certificate (purge leaves files it did not create)

section "5. setup-tls from your own CA, renewal"
CA=/root/nd-test-ca
sudo install -d -m 0700 $CA
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=nd-test-ca \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
    -keyout $CA/rootCA-key.pem -out $CA/rootCA.pem >/dev/null 2>&1
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=not-a-ca \
    -addext basicConstraints=critical,CA:FALSE -keyout $CA/leaf-key.pem -out $CA/leaf.pem >/dev/null 2>&1
sudo cat $CA/rootCA.pem > "$T/ca.pem"
serial() { sudo openssl x509 -in /etc/navidrome/tls/fullchain.pem -noout -serial; }
cc=(curl -fsS -m 5 -o /dev/null --cacert "$T/ca.pem" --resolve music.nd.test:8443:127.0.0.1)
t "refuses a certificate that is not a CA" bash -c "! sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/leaf.pem --ca-key $CA/leaf-key.pem; ! sudo test -e /etc/navidrome/tls/fullchain.pem"
sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/rootCA.pem --ca-key $CA/rootCA-key.pem > "$T/st.log" 2>&1; rc=$?
t "setup-tls issues and enables (SERVER_NAME becomes the name)" bash -c "[ $rc = 0 ] && sudo grep -qx 'SERVER_NAME=music.nd.test' $NG"
t "a client trusting only the CA connects (no -k)" bash -c "for _ in 1 2 3 4 5; do ${cc[*]} https://music.nd.test:8443/app/ && exit 0; sleep 1; done; exit 1"
t "key and renewal settings root-only" bash -c "[ \"\$(sudo stat -L -c %a /etc/navidrome/tls/privkey.pem /etc/navidrome/tls/renew.env | sort -u)\" = 600 ]"
t "renewal timer stays off by default" bash -c "! systemctl is-enabled navidrome-tls-renew.timer"
s0=$(serial)
t "renew when not due: unchanged" bash -c "sudo navidrome-nginx renew && [ \"\$(sudo openssl x509 -in /etc/navidrome/tls/fullchain.pem -noout -serial)\" = '$s0' ]"
sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/rootCA.pem --ca-key $CA/rootCA-key.pem --timer > "$T/st.log" 2>&1; rc=$?
t "setup-tls --timer enables the renewal timer" bash -c "[ $rc = 0 ] && systemctl is-enabled navidrome-tls-renew.timer && systemctl is-active navidrome-tls-renew.timer"
s1=$(serial)
sudo sed -i 's/^RENEW_BEFORE=.*/RENEW_BEFORE=400/' /etc/navidrome/tls/renew.env
sudo systemctl start navidrome-tls-renew.service; rc=$?
t "renewal service (sandboxed) reissues when due" bash -c "[ $rc = 0 ] && [ \"\$(sudo openssl x509 -in /etc/navidrome/tls/fullchain.pem -noout -serial)\" != '$s1' ]"
t "the renewed certificate is served and trusted" bash -c "sleep 2; ${cc[*]} https://music.nd.test:8443/app/"
sudo sed -i 's/^RENEW_BEFORE=.*/RENEW_BEFORE=30/' /etc/navidrome/tls/renew.env

section "5b. Certificate pair switched in one step; failures keep the pair in use"
TD=/etc/navidrome/tls
cur() { sudo readlink $TD/current; }
nver() { sudo find $TD/versions -mindepth 1 -maxdepth 1 -type d | wc -l; }
st() { sudo navidrome-nginx setup-tls --name music.nd.test "$@" > "$T/st.log" 2>&1; }
served() {  # the site answers a client trusting only the test root (retried: nginx reloads)
  for _ in 1 2 3 4 5; do
    curl -fsS -m 5 -o /dev/null --cacert "$T/ca.pem" --resolve music.nd.test:8443:127.0.0.1 https://music.nd.test:8443/app/ && return 0
    sleep 1
  done
  return 1
}
export -f served; export T
t "fullchain.pem and privkey.pem are links into current/" bash -c "[ \"\$(sudo readlink $TD/fullchain.pem)\" = current/fullchain.pem ] && [ \"\$(sudo readlink $TD/privkey.pem)\" = current/privkey.pem ]"
t "current points to one pair in versions/" bash -c "sudo readlink $TD/current | grep -q '^versions/' && sudo test -f $TD/current/privkey.pem"
t "only the pair in use is kept" [ "$(nver)" = 1 ]
t "pair directory and key root-only" bash -c "[ \"\$(sudo find $TD/versions -mindepth 1 \( -type d -o -name privkey.pem \) -printf '%m\n' | sort -u | tr '\n' ' ')\" = '600 750 ' ]"
t "the CA key was not copied" bash -c "! sudo grep -rl 'PRIVATE KEY' $TD | grep -v privkey.pem"
sudo openssl genpkey -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out $CA/other-key.pem >/dev/null 2>&1
s3=$(serial) c3=$(cur)
sudo sed -i "s|^CA_KEY=.*|CA_KEY=$CA/other-key.pem|" $TD/renew.env
t "renew with the wrong CA key fails" bash -c "! sudo navidrome-nginx renew --force"
t "  ...and the pair in use is unchanged and served" bash -c "[ \"\$(sudo openssl x509 -in $TD/fullchain.pem -noout -serial)\" = '$s3' ] && [ \"\$(sudo readlink $TD/current)\" = '$c3' ] && ${cc[*]} https://music.nd.test:8443/app/"
sudo sed -i "s|^CA_KEY=.*|CA_KEY=$CA/rootCA-key.pem|" $TD/renew.env
echo 'this is not nginx syntax;' | sudo tee /etc/nginx/conf.d/zz-nd-broken.conf >/dev/null
t "renew when nginx -t fails is refused" bash -c "! sudo navidrome-nginx renew --force"
t "  ...the previous pair is switched back, the new one removed" bash -c "[ \"\$(sudo readlink $TD/current)\" = '$c3' ] && [ \"\$(sudo find $TD/versions -mindepth 1 -maxdepth 1 -type d | wc -l)\" = 1 ] && [ \"\$(sudo openssl x509 -in $TD/fullchain.pem -noout -serial)\" = '$s3' ]"
sudo rm -f /etc/nginx/conf.d/zz-nd-broken.conf
t "  ...and still served once nginx is fixed" bash -c "sudo nginx -t && ${cc[*]} https://music.nd.test:8443/app/"
t "renew refuses an unknown option" bash -c "! sudo navidrome-nginx renew --forse 2>&1 | grep -q renewed && sudo navidrome-nginx renew --forse 2>&1 | grep -q 'unknown option'"
t "renew refuses extra arguments" bash -c "! sudo navidrome-nginx renew --force extra 2>&1 | grep -q renewed && sudo navidrome-nginx renew --force extra 2>&1 | grep -q usage && [ \"\$(sudo readlink $TD/current)\" = '$c3' ]"
# without openssl, enable must refuse rather than skip the certificate checks
sudo mv /usr/bin/openssl /usr/bin/openssl.nd-test
sudo cp -p /etc/nginx/sites-available/navidrome "$T/site.before"
sudo navidrome-nginx enable > "$T/noossl.log" 2>&1; rc=$?
sudo mv /usr/bin/openssl.nd-test /usr/bin/openssl
t "enable without openssl refuses clearly" bash -c "[ $rc != 0 ] && grep -q 'openssl is needed' '$T/noossl.log'"
t "  ...and leaves the site unchanged" sudo cmp -s "$T/site.before" /etc/nginx/sites-available/navidrome
sudo flock $TD/.lock sleep 6 & lp=$!; sleep 1
t "a second renewal while one runs is refused (lock)" bash -c "sudo navidrome-nginx renew --force 2>&1 | grep -q 'another setup-tls or renew is running' && [ \"\$(sudo readlink $TD/current)\" = '$c3' ]"
wait $lp
sudo install -d -m 0750 $TD/versions/.new.crashed; sudo ln -sfn versions/nowhere $TD/current.tmp
t "renew after an interrupted run succeeds" sudo navidrome-nginx renew --force
t "  ...leftovers cleaned, one pair, served" bash -c "! sudo test -e $TD/versions/.new.crashed && ! sudo test -L $TD/current.tmp && [ \"\$(sudo find $TD/versions -mindepth 1 -maxdepth 1 -type d | wc -l)\" = 1 ] && served"
# flat files as older package versions wrote them
sudo cp -L $TD/fullchain.pem "$T/flat-cert"; sudo cp -L $TD/privkey.pem "$T/flat-key"
sudo rm -rf $TD/fullchain.pem $TD/privkey.pem $TD/current $TD/versions
sudo install -m 0644 "$T/flat-cert" $TD/fullchain.pem; sudo install -m 0600 "$T/flat-key" $TD/privkey.pem; sudo rm -f "$T/flat-key"
t "the old flat layout still serves" bash -c "sudo navidrome-nginx enable && served"
s4=$(serial)
t "renew moves the flat files into the new layout" bash -c "sudo navidrome-nginx renew --force && [ \"\$(sudo readlink $TD/fullchain.pem)\" = current/fullchain.pem ] && [ \"\$(sudo openssl x509 -in $TD/fullchain.pem -noout -serial)\" != '$s4' ] && [ \"\$(sudo find $TD/versions -mindepth 1 -maxdepth 1 -type d | wc -l)\" = 1 ]"
t "  ...and the renewed pair is served" served

section "5c. Intermediate CA (root key offline)"
ica() {  # ica NAME ISSUER [PATHLEN]: an intermediate CA signed by ISSUER
    printf '%s\n' "basicConstraints=critical,CA:TRUE${3:+,pathlen:$3}" "keyUsage=critical,keyCertSign,cRLSign" > "$T/ica.cnf"
    sudo openssl req -new -newkey rsa:2048 -nodes -subj "/CN=$1" -keyout $CA/$1-key.pem -out "$T/$1.csr" >/dev/null 2>&1
    sudo openssl x509 -req -in "$T/$1.csr" -CA $CA/$2.pem -CAkey $CA/$2-key.pem -set_serial 0x$RANDOM$RANDOM \
        -days 3000 -sha256 -extfile "$T/ica.cnf" -out $CA/$1.pem >/dev/null 2>&1
}
ica nd-int rootCA 0
sudo mv $CA/rootCA-key.pem $CA/offline-root-key.pem
s5=$(serial)
t "an intermediate without --root is refused, pair unchanged" bash -c "! sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/nd-int.pem --ca-key $CA/nd-int-key.pem 2>&1 | grep -q issued && [ \"\$(sudo openssl x509 -in $TD/fullchain.pem -noout -serial)\" = '$s5' ]"
t "--root that is not the intermediate's root is refused" bash -c "! sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/nd-int.pem --ca-key $CA/nd-int-key.pem --root $CA/leaf.pem"
st --ca $CA/nd-int.pem --ca-key $CA/nd-int-key.pem --root $CA/rootCA.pem; rc=$?
t "setup-tls from an intermediate, root key offline" [ "$rc" = 0 ]
t "renew.env records the root" sudo grep -qx "ROOT=$CA/rootCA.pem" $TD/renew.env
t "served chain: certificate + intermediate" bash -c "[ \"\$(sudo grep -c 'BEGIN CERTIFICATE' $TD/current/fullchain.pem)\" = 2 ]"
t "a client trusting only the root connects" served
t "renewal from the intermediate (root key still offline)" bash -c "sudo navidrome-nginx renew --force && served"
sudo mv $CA/offline-root-key.pem $CA/rootCA-key.pem
ica nd-int1 rootCA 1; ica nd-int2 nd-int1 0
t "a CA not issued by --chain is refused" bash -c "! sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/nd-int2.pem --ca-key $CA/nd-int2-key.pem --root $CA/rootCA.pem --chain $CA/nd-int.pem"
st --ca $CA/nd-int2.pem --ca-key $CA/nd-int2-key.pem --root $CA/rootCA.pem --chain $CA/nd-int1.pem; rc=$?
t "setup-tls from a second-level intermediate with --chain" bash -c "[ $rc = 0 ] && sudo grep -qx 'CHAIN=$CA/nd-int1.pem' $TD/renew.env && [ \"\$(sudo grep -c 'BEGIN CERTIFICATE' $TD/current/fullchain.pem)\" = 3 ] && served"
t "status shows days left and the pair in use" bash -c "sudo navidrome-nginx status | grep -q 'days left' && sudo navidrome-nginx status | grep -q 'pair in use: $TD/versions/'"
# a root that may sign only server certificates (pathlen:0, as mkcert makes its root):
# an intermediate under it is rejected by every device, so setup-tls must refuse it
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=nd-root-pathlen0 \
    -addext basicConstraints=critical,CA:TRUE,pathlen:0 -addext keyUsage=critical,keyCertSign,cRLSign \
    -keyout $CA/root0-key.pem -out $CA/root0.pem >/dev/null 2>&1
ica nd-int0 root0 0
s6=$(serial) c6=$(cur)
sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/nd-int0.pem --ca-key $CA/nd-int0-key.pem --root $CA/root0.pem > "$T/p0.log" 2>&1; rc=$?
t "an intermediate under a pathlen:0 root is refused" bash -c "[ $rc != 0 ] && grep -q 'path length' '$T/p0.log'"
t "  ...and the pair in use is unchanged and served" bash -c "[ \"\$(sudo openssl x509 -in $TD/fullchain.pem -noout -serial)\" = '$s6' ] && [ \"\$(sudo readlink $TD/current)\" = '$c6' ] && served"
t "a root given as --ca with a different --root is refused" bash -c "! sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/rootCA.pem --ca-key $CA/rootCA-key.pem --root $CA/root0.pem"
sudo sed -i '/^ROOT=/d' $TD/renew.env
t "renewal from an intermediate without ROOT in renew.env is refused" bash -c "! sudo navidrome-nginx renew --force 2>&1 | grep -q renewed && sudo navidrome-nginx renew --force 2>&1 | grep -q 'give the root' && [ \"\$(sudo readlink $TD/current)\" = '$c6' ]"
st --ca $CA/rootCA.pem --ca-key $CA/rootCA-key.pem --timer; rc=$?
t "back to the root CA directly (timer kept)" bash -c "[ $rc = 0 ] && served && systemctl is-enabled navidrome-tls-renew.timer"

section "6. Remove and purge"
sudo apt-get remove -y navidrome >/dev/null 2>&1
t "remove stops the service and the renewal timer" bash -c "! systemctl is-active --quiet navidrome && ! systemctl is-active --quiet navidrome-tls-renew.timer && ! pgrep -x navidrome"
t "remove keeps settings, data and the site file" bash -c "test -f $TOML && test -f /etc/default/navidrome && sudo test -f /var/lib/navidrome/navidrome.db && test -f /etc/nginx/sites-available/navidrome"
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends "$DEB" >/dev/null 2>&1
t "reinstall after remove: the service runs again and the site serves it" bash -c "systemctl is-active --quiet navidrome && for _ in \$(seq 30); do ${cc[*]} https://music.nd.test:8443/app/ && exit 0; sleep 1; done; exit 1"
t "  neither the service nor the renewal timer is left masked (remove masks them)" bash -c "[ \"\$(systemctl is-enabled navidrome)\" = enabled ] && [ \"\$(systemctl is-enabled navidrome-tls-renew.timer)\" = enabled ]"
sudo apt-get purge -y navidrome > "$T/purge.log" 2>&1
t "purge removes the nginx site and its link" bash -c "! test -e /etc/nginx/sites-available/navidrome && ! test -L /etc/nginx/sites-enabled/navidrome"
t "purge removes /etc/navidrome (settings, issued certificate) and /etc/default/navidrome" bash -c "! test -e /etc/navidrome && ! test -e /etc/default/navidrome"
t "purge keeps the data folder and says so" bash -c "sudo test -f /var/lib/navidrome/navidrome.db && grep -q 'was kept' '$T/purge.log'"
t "purge keeps the navidrome user" getent passwd navidrome
t "no unit state left behind" bash -c "! systemctl list-unit-files navidrome.service | grep -q masked && ! test -L /etc/systemd/system/multi-user.target.wants/navidrome.service"
t "purge leaves no renewal timer enabled" bash -c "! test -L /etc/systemd/system/timers.target.wants/navidrome-tls-renew.timer"
t "nginx still valid after the purge" sudo nginx -t
wipe

printf '\n########## %s passed, %s failed\n' "$P" "$F"
for f in "${FAILS[@]}"; do echo "  FAILED: $f"; done
[ "$F" = 0 ]
