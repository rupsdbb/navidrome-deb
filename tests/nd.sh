# SPDX-License-Identifier: GPL-3.0-or-later
# shellcheck shell=bash
# Small Navidrome API client for the tests (sourced): its native API (admin account, login)
# and the Subsonic API music apps use. Talks to $ND (default http://127.0.0.1:4533); extra
# curl options (TLS, --resolve) in the array ND_CURL.
ND=${ND:-http://127.0.0.1:4533}
ND_CURL=(${ND_CURL[@]+"${ND_CURL[@]}"})
ND_USER=${ND_USER:-admin}
ND_PASS=${ND_PASS:-package-test-password}

ndc() { curl -sS -m 30 "${ND_CURL[@]}" "$@"; }
# nd_up: the web interface answers (up to 60 s)
nd_up() { for _ in $(seq 60); do ndc -f -o /dev/null "$ND/app/" 2>/dev/null && return 0; sleep 1; done; return 1; }
# nd_create_admin: the first account (Navidrome accepts this only while it has no user)
nd_create_admin() {
  ndc -f -o /dev/null -H 'Content-Type: application/json' \
    -d "{\"username\":\"$ND_USER\",\"password\":\"$ND_PASS\"}" "$ND/auth/createAdmin"
}
# nd_token: log in, print the session token (JWT)
nd_token() {
  ndc -f -H 'Content-Type: application/json' -d "{\"username\":\"$ND_USER\",\"password\":\"$1\"}" "$ND/auth/login" \
    | python3 -I -c 'import json, sys; print(json.load(sys.stdin)["token"])'
}
# sub METHOD [key=value...]: a Subsonic API call (JSON), printed
sub() {
  local m=$1; shift
  local q="u=$ND_USER&p=$ND_PASS&v=1.16.1&c=package-test&f=json" kv
  for kv in "$@"; do q+="&$kv"; done
  ndc -f "$ND/rest/$m.view?$q"
}
# sub_ok METHOD: the call answers with status "ok"
sub_ok() { sub "$@" | python3 -I -c 'import json, sys; sys.exit(json.load(sys.stdin)["subsonic-response"]["status"] != "ok")'; }
# nd_scan: start a library scan and wait until it is done (up to 60 s)
nd_scan() {
  sub startScan >/dev/null || return 1
  for _ in $(seq 60); do
    sub getScanStatus | python3 -I -c 'import json, sys; sys.exit(json.load(sys.stdin)["subsonic-response"]["scanStatus"]["scanning"])' && return 0
    sleep 1
  done
  return 1
}
# nd_song_id TITLE: the id of a song found by title (empty if none)
nd_song_id() {
  sub search3 "query=$(python3 -I -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1")" | python3 -I -c '
import json, sys
r = json.load(sys.stdin)["subsonic-response"].get("searchResult3", {})
print(next((s["id"] for s in r.get("song", []) if s["title"] == sys.argv[1]), ""))' "$1"
}
# make_tone DIR TITLE: a 5-second tagged MP3 (ffmpeg, which navidrome depends on)
make_tone() {
  install -d "$1/Test Artist/Test Album"
  ffmpeg -loglevel error -f lavfi -i sine=frequency=440:duration=5 -metadata title="$2" \
    -metadata artist="Test Artist" -metadata album="Test Album" -metadata track=1 -c:a libmp3lame -y \
    "$1/Test Artist/Test Album/$2.mp3"
}
