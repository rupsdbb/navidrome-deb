# SPDX-License-Identifier: GPL-3.0-or-later
# Write the provenance manifest of a package in out/ (JSON, on stdout) from PROV_* variables
# set by build-navidrome-deb.sh. Every published file traces back through it: Navidrome's
# .deb to the upstream release and its checksums, navidrome-nginx to the kit commit.
import json, os

e = os.environ.get
manifest = {
    "format": "navidrome-deb-provenance/1",
    "package": {
        "name": e("PROV_PACKAGE"),
        "version": e("PROV_DEB_VERSION"),
        "architecture": e("PROV_DEB_ARCH"),
        "file": e("PROV_DEB"),
        "sha256": e("PROV_DEB_SHA256"),
    },
    "build": {
        "kit_commit": e("PROV_KIT_COMMIT") or None,
    },
}
if e("PROV_PACKAGE") == "navidrome":
    manifest["upstream"] = {
        "release": e("PROV_VERSION"),
        "url": e("PROV_URL") + "/",
        "file": e("PROV_ASSET"),
        "checksums_file": e("PROV_SUMS_FILE"),
        "checksums_sha256": e("PROV_SUMS_SHA"),
        "program_sha256": e("PROV_PROGRAM_SHA"),
        "unchanged": True,
        "checks": ["the checksums file matches GitHub's asset digest",
                   "the .deb matches the checksums file and GitHub's asset digest",
                   "package name, version and architecture as expected",
                   "the program is an ELF executable of the architecture"],
        "reviewed_in": "upstream-reviewed/releases",
    }
else:
    manifest["package"]["source_date_epoch"] = int(e("PROV_SOURCE_DATE_EPOCH"))
    manifest["build"]["inputs_sha256"] = e("PROV_FPR")
    manifest["build"]["distribution"] = e("PROV_DIST")
print(json.dumps(manifest, indent=2))
