#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Lifecycle test of the two packages as a client installs them: Navidrome's own package (the
# service its postinst generates, the first account, a library scan, streaming and
# transcoding, reinstall) and navidrome-nginx (the HTTPS site: refusals, forwarding to
# Navidrome's address from navidrome.toml or the service's environment, streams and server-
# sent events through nginx, HSTS, redirect, a foreign site file, setup-tls and renewal,
# remove and purge).
#
#   tests/package-test.sh <navidrome_*.deb for this machine> <navidrome-nginx_*_all.deb>
#
# TEST MACHINE ONLY: it installs, reinstalls, removes and purges both packages and deletes
# /var/lib/navidrome, /opt/navidrome, /etc/navidrome, /etc/navidrome-nginx and
# /etc/sysconfig/navidrome at the start and the end. Port 4533 must be free; the nginx site
# uses 127.0.0.1:8443/8080. Needs: sudo without a password (or root), curl, python3,
# openssl, ss; nginx and ffmpeg come in as dependencies.
set -u
KIT=$(cd "$(dirname "$0")/.." && pwd)
ND_DEB=$(readlink -f "${1:?usage: $0 <navidrome_*.deb> <navidrome-nginx_*_all.deb>}")
NG_DEB=$(readlink -f "${2:?usage: $0 <navidrome_*.deb> <navidrome-nginx_*_all.deb>}")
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
MUSIC=/opt/navidrome/music
pid() { systemctl show -P MainPID navidrome; }
wipe() {
  sudo systemctl stop navidrome 2>/dev/null
  sudo apt-get purge -y navidrome-nginx navidrome >/dev/null 2>&1
  sudo rm -rf /var/lib/navidrome /opt/navidrome /etc/navidrome /etc/navidrome-nginx /etc/sysconfig/navidrome \
    /etc/systemd/system/navidrome.service /root/nd-test-ca
  sudo systemctl daemon-reload
}
v=$(dpkg-deb -f "$ND_DEB" Version)

section "0. Test machine"
t "port 4533 is free" bash -c "! ss -Hlnt | awk '{print \$4}' | grep -qE ':4533\$'"
t "ports 127.0.0.1:8443 and :8080 are free (the nginx site test)" bash -c "! ss -Hlnt | awk '{print \$4}' | grep -qE '^(127\.0\.0\.1|0\.0\.0\.0|\*|\[::\]):(8443|8080)\$'"
wipe
t "no renewal timer enabled before the test" bash -c "! test -L /etc/systemd/system/timers.target.wants/navidrome-tls-renew.timer"

section "1. Navidrome's package: fresh install"
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$ND_DEB" > "$T/install.log" 2>&1; rc=$?
t "apt installs navidrome $v (with ffmpeg)" bash -c "[ $rc = 0 ] && [ \"\$(dpkg-query -W -f='\${Version}' navidrome)\" = '$v' ] && command -v ffmpeg"
t "system user navidrome" getent passwd navidrome
t "the package generated navidrome.service and enabled it" bash -c "[ -f /etc/systemd/system/navidrome.service ] && systemctl is-enabled --quiet navidrome"
sudo systemctl start navidrome   # (its postinst enables the service on a first install; it does not start it)
t "service active" bash -c "for _ in \$(seq 30); do systemctl is-active --quiet navidrome && exit 0; sleep 1; done; exit 1"
# (read from the running process, retried: right after start Navidrome may still be restarting)
t "runs as navidrome, not root" bash -c "u=\$(id -u navidrome); for _ in \$(seq 30); do p=\$(systemctl show -P MainPID navidrome); [ \"\$p\" != 0 ] && [ \"\$(awk '/^Uid:/ { print \$2 }' /proc/\$p/status 2>/dev/null)\" = \"\$u\" ] && exit 0; sleep 1; done; exit 1"
t "with /etc/navidrome/navidrome.toml" bash -c "for _ in \$(seq 30); do p=\$(systemctl show -P MainPID navidrome); [ \"\$p\" != 0 ] && tr '\0' ' ' < /proc/\$p/cmdline 2>/dev/null | grep -q -- '-c /etc/navidrome/navidrome.toml' && exit 0; sleep 1; done; exit 1"
t "web interface answers on 4533" nd_up
t "  on all addresses (upstream's default)" bash -c "ss -Hlnt | awk '{print \$4}' | grep -qE '^(0\.0\.0\.0|\*|\[::\]):4533\$'"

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
t "stream: the original file" bash -c "ndc -f -o '$T/orig' \"\$ND/rest/stream.view?u=\$ND_USER&p=\$ND_PASS&v=1.16.1&c=t&id=$SID\" && cmp -s '$T/orig' '$MUSIC/Test Artist/Test Album/Package Test Tone.mp3'"
t "stream: transcoded to Opus (ffmpeg, run by the service)" bash -c "ndc -f -D '$T/h' -o '$T/opus' \"\$ND/rest/stream.view?u=\$ND_USER&p=\$ND_PASS&v=1.16.1&c=t&id=$SID&format=opus&maxBitRate=96\" && grep -qi '^content-type: audio/ogg' '$T/h' && [ \$(stat -c %s '$T/opus') -gt 10000 ]"

section "3. Reinstall"
p1=$(pid)
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y --reinstall "$ND_DEB" >/dev/null 2>&1; rc=$?
t "reinstall" [ "$rc" = 0 ]
t "  restarts the service" bash -c "for _ in \$(seq 30); do systemctl is-active --quiet navidrome && [ \"\$(systemctl show -P MainPID navidrome)\" != '$p1' ] && exit 0; sleep 1; done; exit 1"
t "  keeps the account and the library" bash -c "nd_up && sub_ok ping && [ -n \"\$(nd_song_id 'Package Test Tone')\" ]"

section "4. navidrome-nginx: install"
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$NG_DEB" > "$T/ng-install.log" 2>&1; rc=$?
t "apt installs navidrome-nginx (with nginx)" bash -c "[ $rc = 0 ] && dpkg-query -W -f='\${Status}\n' navidrome-nginx nginx | grep -c 'install ok installed' | grep -qx 2"
t "  and says how to set it up" grep -q 'off until you set it up' "$T/ng-install.log"
t "/etc/navidrome-nginx root-only 0750, with nginx.env" bash -c "[ \"\$(sudo stat -c '%a %U:%G' /etc/navidrome-nginx)\" = '750 root:root' ] && sudo test -f /etc/navidrome-nginx/nginx.env"
t "nginx.env is not a conffile" bash -c "! dpkg-query -W -f='\${Conffiles}' navidrome-nginx | grep -q ."
t "manual page installed" test -f /usr/share/man/man8/navidrome-nginx.8.gz
t "site not enabled after installation" bash -c "! test -e /etc/nginx/sites-enabled/navidrome"
t "dpkg --verify clean" bash -c "[ -z \"\$(dpkg --verify navidrome-nginx)\" ]"
t "renewal timer known but not enabled" bash -c "systemctl list-unit-files navidrome-tls-renew.timer | grep -q navidrome-tls-renew.timer && ! systemctl is-enabled navidrome-tls-renew.timer"

section "5. The nginx site"
NG=/etc/navidrome-nginx/nginx.env
t "enable refuses without SERVER_NAME" bash -c "! sudo navidrome-nginx enable && ! test -e /etc/nginx/sites-available/navidrome"
sudo sed -i -e 's/^SERVER_NAME=.*/SERVER_NAME=nd.test/' -e 's/^LISTEN_HTTPS=.*/LISTEN_HTTPS=127.0.0.1:8443/' \
    -e 's/^LISTEN_HTTP=.*/LISTEN_HTTP=127.0.0.1:8080/' $NG
t "enable refuses without a certificate" bash -c "! sudo navidrome-nginx enable && ! test -e /etc/nginx/sites-enabled/navidrome"
sudo install -d -m 0750 /etc/navidrome-nginx/tls
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj /CN=other.test -addext subjectAltName=DNS:other.test \
    -keyout /etc/navidrome-nginx/tls/privkey.pem -out /etc/navidrome-nginx/tls/fullchain.pem >/dev/null 2>&1
t "enable refuses a certificate for another name" bash -c "! sudo navidrome-nginx enable && ! test -e /etc/nginx/sites-enabled/navidrome"
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 90 -subj /CN=nd.test -addext subjectAltName=DNS:nd.test \
    -keyout /etc/navidrome-nginx/tls/privkey.pem -out /etc/navidrome-nginx/tls/fullchain.pem >/dev/null 2>&1
sudo navidrome-nginx enable > "$T/enable.log" 2>&1; rc=$?
t "enable with a matching certificate" [ "$rc" = 0 ]
t "  forwards to 127.0.0.1:4533 (Navidrome's default all-addresses, reached locally)" grep -q 'proxy_pass http://127.0.0.1:4533;' /etc/nginx/sites-available/navidrome
t "  and notes that Navidrome is reachable without TLS" grep -q 'also reachable without TLS on port 4533' "$T/enable.log"
t "  no buffering of responses or requests" bash -c "grep -q 'proxy_buffering off;' /etc/nginx/sites-available/navidrome && grep -q 'proxy_request_buffering off;' /etc/nginx/sites-available/navidrome"
hs() { ND=https://nd.test:8443 ND_CURL="-k --resolve nd.test:8443:127.0.0.1" bash -c "ND_CURL=(\$ND_CURL); $*"; }
t "HTTPS: the web interface" hs 'ndc -f -o /dev/null "$ND/app/"'
t "HTTPS: Subsonic API ping" hs 'sub_ok ping'
t "HTTPS: login through the site" hs 'test -n "$(nd_token "$ND_PASS")"'
t "HTTPS: a transcoded stream" bash -c "curl -fsS -k -m 30 --resolve nd.test:8443:127.0.0.1 -o '$T/opus2' \"https://nd.test:8443/rest/stream.view?u=$ND_USER&p=$ND_PASS&v=1.16.1&c=t&id=$SID&format=opus\" && [ \$(stat -c %s '$T/opus2') -gt 10000 ]"
TOKEN=$(nd_token "$ND_PASS" 2>/dev/null)
timeout 8 curl -sS -N -k --resolve nd.test:8443:127.0.0.1 -H "x-nd-authorization: Bearer $TOKEN" \
  "https://nd.test:8443/api/events?jwt=$TOKEN" > "$T/events" 2>/dev/null
t "HTTPS: server-sent events arrive while the stream stays open" grep -q '^event:\|^data:\|^:' "$T/events"
t "HSTS header sent" bash -c "curl -sS -k -D - -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ | grep -qi '^strict-transport-security: max-age=31536000'"
t "HTTP redirects to HTTPS" bash -c "curl -sS -o /dev/null -w '%{http_code} %{redirect_url}' --resolve nd.test:8080:127.0.0.1 http://nd.test:8080/x | grep -qx '301 https://nd.test/x'"

# Navidrome's address from navidrome.toml, then from the service's environment file
sudo sed -i '/^Address\|^Port/d' $TOML; printf 'Address = "127.0.0.1"\nPort = 4600\n' | sudo tee -a $TOML >/dev/null
sudo systemctl restart navidrome
sudo navidrome-nginx enable > "$T/enable2.log" 2>&1; rc=$?
t "Address/Port in navidrome.toml: forwards to 127.0.0.1:4600" bash -c "[ $rc = 0 ] && grep -q 'proxy_pass http://127.0.0.1:4600;' /etc/nginx/sites-available/navidrome"
t "  without the all-addresses note" bash -c "! grep -q 'without TLS' '$T/enable2.log'"
t "  and the site reaches Navidrome there" bash -c "for _ in \$(seq 30); do curl -fsS -k -m 5 -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ && exit 0; sleep 1; done; exit 1"
t "  Navidrome no longer listens on all addresses" bash -c "! ss -Hlnt | awk '{print \$4}' | grep -qE '^(0\.0\.0\.0|\*|\[::\]):(4533|4600)\$'"
sudo install -d /etc/sysconfig; echo 'ND_PORT=4601' | sudo tee /etc/sysconfig/navidrome >/dev/null
sudo systemctl restart navidrome
sudo navidrome-nginx enable >/dev/null 2>&1; rc=$?
t "ND_PORT in /etc/sysconfig/navidrome takes precedence (as for Navidrome)" bash -c "[ $rc = 0 ] && grep -q 'proxy_pass http://127.0.0.1:4601;' /etc/nginx/sites-available/navidrome && for _ in \$(seq 30); do curl -fsS -k -m 5 -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ && exit 0; sleep 1; done; exit 1"
sudo rm -f /etc/sysconfig/navidrome; sudo systemctl restart navidrome
sudo navidrome-nginx enable >/dev/null 2>&1
t "back on 4600 after the environment file is gone" bash -c "grep -q 'proxy_pass http://127.0.0.1:4600;' /etc/nginx/sites-available/navidrome && for _ in \$(seq 30); do curl -fsS -k -m 5 -o /dev/null --resolve nd.test:8443:127.0.0.1 https://nd.test:8443/app/ && exit 0; sleep 1; done; exit 1"

sudo sed -i 's/^HSTS_MAX_AGE=.*/HSTS_MAX_AGE=bad/' $NG
cp_site=$(cat /etc/nginx/sites-available/navidrome)
t "invalid settings refused, site unchanged" bash -c "! sudo navidrome-nginx enable && [ \"\$(cat /etc/nginx/sites-available/navidrome)\" = \"\$0\" ]" "$cp_site"
sudo sed -i 's/^HSTS_MAX_AGE=.*/HSTS_MAX_AGE=31536000/' $NG
sudo sed -i 's/^MAX_BODY=.*/MAX_BODY=1g;evil/' $NG
t "MAX_BODY is validated" bash -c "! sudo navidrome-nginx enable"
sudo sed -i 's/^MAX_BODY=.*/MAX_BODY=50m/' $NG
sudo apt-get install -y --reinstall "$NG_DEB" >/dev/null 2>&1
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
sudo rm -rf /etc/navidrome-nginx/tls   # test certificate (purge leaves files it did not create)

section "6. setup-tls from your own CA, renewal"
CA=/root/nd-test-ca
sudo install -d -m 0700 $CA
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=nd-test-ca \
    -addext basicConstraints=critical,CA:TRUE -addext keyUsage=critical,keyCertSign,cRLSign \
    -keyout $CA/rootCA-key.pem -out $CA/rootCA.pem >/dev/null 2>&1
sudo openssl req -x509 -newkey rsa:2048 -nodes -days 3650 -subj /CN=not-a-ca \
    -addext basicConstraints=critical,CA:FALSE -keyout $CA/leaf-key.pem -out $CA/leaf.pem >/dev/null 2>&1
sudo cat $CA/rootCA.pem > "$T/ca.pem"
serial() { sudo openssl x509 -in /etc/navidrome-nginx/tls/fullchain.pem -noout -serial; }
cc=(curl -fsS -m 5 -o /dev/null --cacert "$T/ca.pem" --resolve music.nd.test:8443:127.0.0.1)
t "refuses a certificate that is not a CA" bash -c "! sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/leaf.pem --ca-key $CA/leaf-key.pem; ! sudo test -e /etc/navidrome-nginx/tls/fullchain.pem"
sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/rootCA.pem --ca-key $CA/rootCA-key.pem > "$T/st.log" 2>&1; rc=$?
t "setup-tls issues and enables (SERVER_NAME becomes the name)" bash -c "[ $rc = 0 ] && sudo grep -qx 'SERVER_NAME=music.nd.test' $NG"
t "a client trusting only the CA connects (no -k)" "${cc[@]}" https://music.nd.test:8443/app/
t "key and renewal settings root-only" bash -c "[ \"\$(sudo stat -c %a /etc/navidrome-nginx/tls/privkey.pem /etc/navidrome-nginx/tls/renew.env | sort -u)\" = 600 ]"
t "renewal timer stays off by default" bash -c "! systemctl is-enabled navidrome-tls-renew.timer"
s0=$(serial)
t "renew when not due: unchanged" bash -c "sudo navidrome-nginx renew && [ \"\$(sudo openssl x509 -in /etc/navidrome-nginx/tls/fullchain.pem -noout -serial)\" = '$s0' ]"
sudo navidrome-nginx setup-tls --name music.nd.test --ca $CA/rootCA.pem --ca-key $CA/rootCA-key.pem --timer > "$T/st.log" 2>&1; rc=$?
t "setup-tls --timer enables the renewal timer" bash -c "[ $rc = 0 ] && systemctl is-enabled navidrome-tls-renew.timer && systemctl is-active navidrome-tls-renew.timer"
s1=$(serial)
sudo sed -i 's/^RENEW_BEFORE=.*/RENEW_BEFORE=400/' /etc/navidrome-nginx/tls/renew.env
sudo systemctl start navidrome-tls-renew.service; rc=$?
t "renewal service (sandboxed) reissues when due" bash -c "[ $rc = 0 ] && [ \"\$(sudo openssl x509 -in /etc/navidrome-nginx/tls/fullchain.pem -noout -serial)\" != '$s1' ]"
t "the renewed certificate is served and trusted" bash -c "sleep 2; ${cc[*]} https://music.nd.test:8443/app/"
sudo sed -i 's/^RENEW_BEFORE=.*/RENEW_BEFORE=30/' /etc/navidrome-nginx/tls/renew.env

section "7. Remove and purge navidrome-nginx"
sudo apt-get remove -y navidrome-nginx >/dev/null 2>&1
t "remove keeps the site serving and the settings" bash -c "sudo test -f /etc/navidrome-nginx/nginx.env && ${cc[*]} https://music.nd.test:8443/app/"
t "remove stops the renewal timer" bash -c "! systemctl is-active --quiet navidrome-tls-renew.timer"
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$NG_DEB" >/dev/null 2>&1
t "reinstall after remove: the site keeps working" "${cc[@]}" https://music.nd.test:8443/app/
sudo apt-get purge -y navidrome-nginx >/dev/null 2>&1
t "purge removes the nginx site and its link" bash -c "! test -e /etc/nginx/sites-available/navidrome && ! test -L /etc/nginx/sites-enabled/navidrome"
t "purge removes /etc/navidrome-nginx with the issued certificate" bash -c "! sudo test -e /etc/navidrome-nginx"
t "purge leaves no renewal timer enabled" bash -c "! test -L /etc/systemd/system/timers.target.wants/navidrome-tls-renew.timer"
t "nginx still valid after the purge" sudo nginx -t
t "Navidrome still runs" bash -c "systemctl is-active --quiet navidrome && ND=http://127.0.0.1:4600 nd_up"

section "8. Removing Navidrome's package"
# Navidrome's prerm uninstalls the service it generated ("navidrome service uninstall") but
# does not stop it: the README says to stop it first. Checked as it is, so a change shows.
sudo apt-get remove -y navidrome > "$T/remove.log" 2>&1; rc=$?
t "apt remove while it runs: the unit file is gone, the process keeps running (upstream; README)" \
  bash -c "[ $rc = 0 ] && ! test -e /etc/systemd/system/navidrome.service && systemctl is-active --quiet navidrome"
sudo systemctl stop navidrome
sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y "$ND_DEB" >/dev/null 2>&1; sudo systemctl start navidrome
sudo systemctl disable --now navidrome >/dev/null 2>&1
sudo apt-get purge -y navidrome > "$T/purge.log" 2>&1; rc=$?
t "as the README says (disable --now, then purge): nothing left running or installed" \
  bash -c "[ $rc = 0 ] && ! systemctl is-active --quiet navidrome && ! test -e /etc/systemd/system/navidrome.service && ! pgrep -x navidrome"
wipe

printf '\n########## %s passed, %s failed\n' "$P" "$F"
for f in "${FAILS[@]}"; do echo "  FAILED: $f"; done
[ "$F" = 0 ]
