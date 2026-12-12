#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Smoke test of the staged navidrome package, before it is built:
#   smoke-test.sh <staging-root> <expected version, e.g. 0.65.0>
# The program reports the expected version. Started as the package's unit starts it
# (--configfile, a settings file of its own: data and music folders in a temporary
# directory, 127.0.0.1) in a network namespace with only loopback, it serves its web
# interface; the first account is created through its API, a login gives a token, the
# Subsonic API answers a ping, the database has been written, and the program stops cleanly
# on SIGTERM.
set -euo pipefail
ST=$1; WANT=$2
fail() { echo "SMOKE FAIL: $*" >&2; exit 1; }
B=$ST/usr/bin/navidrome
[ -x "$B" ] || fail "no executable usr/bin/navidrome"
v=$("$B" --version 2>&1 | head -n 1)
[[ $v == "$WANT "* ]] || fail "--version does not report $WANT: $v"
echo "version: $v"

T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
mkdir -m 0750 "$T/data"; mkdir "$T/music"
cat > "$T/navidrome.toml" <<EOS
DataFolder = "$T/data"
MusicFolder = "$T/music"
Address = "127.0.0.1"
Port = 4599
EnableInsightsCollector = false
EOS
cat > "$T/check.py" <<'EOS'
import json, sys, time, urllib.parse, urllib.request
BASE = "http://127.0.0.1:4599"
def call(path, body=None, timeout=10):
    req = urllib.request.Request(BASE + path, method="POST" if body is not None else "GET",
                                 data=None if body is None else json.dumps(body).encode())
    req.add_header("Content-Type", "application/json")
    with urllib.request.urlopen(req, timeout=timeout) as r:
        return r.read()
for _ in range(60):
    try:
        call("/app/"); break
    except Exception as e:
        err = e; time.sleep(0.5)
else:
    sys.exit(f"the web interface did not answer: {err}")
print("web interface: answers")
call("/auth/createAdmin", {"username": "admin", "password": "smoke-test-password"})
tok = json.loads(call("/auth/login", {"username": "admin", "password": "smoke-test-password"})).get("token")
if not tok:
    sys.exit("login gave no token")
print("first account created; login gives a token")
q = urllib.parse.urlencode({"u": "admin", "p": "smoke-test-password", "v": "1.16.1", "c": "smoke", "f": "json"})
r = json.loads(call("/rest/ping.view?" + q))["subsonic-response"]
if r.get("status") != "ok":
    sys.exit(f"Subsonic ping: {r}")
print(f"Subsonic API: ping ok (server {r.get('serverVersion', '?')})")
EOS
cat > "$T/run.sh" <<'EOS'
set -eu
ip link set lo up 2>/dev/null || true
B=$1 T=$2
"$B" --configfile "$T/navidrome.toml" >"$T/log" 2>&1 & pid=$!
trap 'kill $pid 2>/dev/null || true' EXIT
python3 -I "$T/check.py"
[ -s "$T/data/navidrome.db" ] || { echo "no navidrome.db written"; exit 1; }
kill -TERM $pid
for _ in $(seq 30); do kill -0 $pid 2>/dev/null || { wait $pid && rc=0 || rc=$?; trap - EXIT; echo "stopped (exit $rc)"; exit 0; }; sleep 1; done
echo "navidrome did not stop on SIGTERM"; exit 1
EOS
rc=0
out=$(cd "$T" && HOME=$T timeout 180 unshare -rn bash "$T/run.sh" "$B" "$T" 2>&1) || rc=$?
if [ "$rc" != 0 ]; then
  echo "output:" >&2; sed 's/^/  | /' <<<"$out" >&2; tail -n 20 "$T/log" 2>/dev/null | sed 's/^/  log| /' >&2
  fail "run failed (exit $rc)"
fi
sed 's/^/  /' <<<"$out"
echo "smoke test OK: version, web interface, first account, login, Subsonic API, database written, clean stop"
