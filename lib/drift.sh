#!/bin/bash
# SPDX-License-Identifier: GPL-3.0-or-later
# Upstream files the packaging depends on, compared with the copies last reviewed.
#
#   drift.sh snapshot <release-dir> <reviewed-dir>   record them as reviewed
#   drift.sh compare  <reviewed-dir> <release-dir>   exit 1 (diff on stdout) if changed
#
# release-dir: the unpacked release tarball.
#   LICENSE         the licence (named in the package's copyright file)
#   release-files   the tarball's file list (what the package picks from)
#   help-output     "navidrome --help": the command line navidrome.service uses
#                   (--configfile) and the options the README names
# NAVIDROME_DEB_TEST_NO_RUN=1 (tests with stand-in programs only) records a placeholder
# instead of running the program.
set -euo pipefail
gather() {  # release out
  mkdir -p "$2"
  cp "$1/LICENSE" "$2/LICENSE"
  (cd "$1" && find . -mindepth 1 \( -type f -o -type l \) ! -name .done -printf '%P\n' | LC_ALL=C sort) > "$2/release-files"
  if [ "${NAVIDROME_DEB_TEST_NO_RUN:-}" = 1 ]; then
    echo "(not run: test with a stand-in program)" > "$2/help-output"
  else
    # (the usage line names the program as it was started: made path-independent)
    { "$1/navidrome" --help 2>&1 || true; } | sed "s#$1/navidrome#navidrome#g" > "$2/help-output"
  fi
}
case ${1:-} in
  snapshot) gather "$2" "$3" ;;
  compare)
    T=$(mktemp -d); trap 'rm -rf "$T"' EXIT
    gather "$3" "$T"
    rc=0
    for f in LICENSE release-files help-output; do
      diff -u --label "reviewed/$f" --label "release/$f" "$2/$f" "$T/$f" || rc=1
    done
    exit $rc ;;
  *) echo "usage: drift.sh snapshot|compare ..." >&2; exit 2 ;;
esac
