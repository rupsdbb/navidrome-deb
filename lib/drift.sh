#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Upstream packaging the kit depends on, compared with the copies last reviewed.
#
#   drift.sh snapshot <navidrome.deb> <reviewed-dir>   record it as reviewed
#   drift.sh compare  <reviewed-dir> <navidrome.deb>   exit 1 (diff on stdout) if changed
#
# What is recorded from upstream's .deb (read, never installed or run):
#   deb-control     its control file without the fields that change with every release or
#                   architecture (Version, Architecture, Architecture-Variant, Installed-Size)
#   deb-scripts     preinst, postinst, prerm, postrm: they create the navidrome user and,
#                   through "navidrome service install", generate navidrome.service, which
#                   navidrome-nginx and the README describe
#   deb-conffiles   the files dpkg treats as configuration
#   deb-files       the file list (paths, modes, owners)
#   navidrome.toml  the configuration file it ships (navidrome-nginx reads Address and Port
#                   from it)
set -euo pipefail
gather() {  # deb out
  local T; T=$(mktemp -d)
  mkdir -p "$2"
  dpkg-deb -e "$1" "$T/control"
  grep -vE '^(Version|Architecture|Architecture-Variant|Installed-Size):' "$T/control/control" > "$2/deb-control"
  : > "$2/deb-scripts"
  for s in preinst postinst prerm postrm; do
    printf '===== %s\n' "$s" >> "$2/deb-scripts"
    if [ -f "$T/control/$s" ]; then cat "$T/control/$s" >> "$2/deb-scripts"; else echo "(none)" >> "$2/deb-scripts"; fi
  done
  if [ -f "$T/control/conffiles" ]; then cp "$T/control/conffiles" "$2/deb-conffiles"; else : > "$2/deb-conffiles"; fi
  dpkg-deb --fsys-tarfile "$1" | tar -tv --numeric-owner 2>/dev/null \
    | awk '{ printf "%s %s", $1, $2; for (i = 6; i <= NF; i++) printf " %s", $i; print "" }' | LC_ALL=C sort -k3 > "$T/files"
  # (the program's size changes with every release: not part of the comparison)
  cp "$T/files" "$2/deb-files"
  dpkg-deb --fsys-tarfile "$1" | tar -xO ./etc/navidrome/navidrome.toml > "$2/navidrome.toml" 2>/dev/null \
    || echo "(no /etc/navidrome/navidrome.toml in the package)" > "$2/navidrome.toml"
  rm -rf "$T"
}
case ${1:-} in
  snapshot) gather "$2" "$3" ;;
  compare)
    T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
    gather "$3" "$T"
    rc=0
    for f in deb-control deb-scripts deb-conffiles deb-files navidrome.toml; do
      diff -u --label "reviewed/$f" --label "release/$f" "$2/$f" "$T/$f" || rc=1
    done
    exit $rc ;;
  *) echo "usage: drift.sh snapshot|compare ..." >&2; exit 2 ;;
esac
