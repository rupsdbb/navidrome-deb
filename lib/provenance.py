# SPDX-License-Identifier: GPL-3.0-or-later
# Write the provenance manifest of a built package (JSON, on stdout) from PROV_* variables
# set by build-navidrome-deb.sh. Every published program traces back through it to an
# upstream release, its checksums and the kit commit that built it.
import json, os

e = os.environ.get
manifest = {
    "format": "navidrome-deb-provenance/1",
    "package": {
        "name": "navidrome",
        "version": e("PROV_DEB_VERSION"),
        "architecture": e("PROV_DEB_ARCH"),
        "distribution": e("PROV_DIST"),
        "file": e("PROV_DEB"),
        "sha256": e("PROV_DEB_SHA256"),
        "source_date_epoch": int(e("PROV_SOURCE_DATE_EPOCH")),
    },
    "upstream": {
        "release": e("PROV_VERSION"),
        "url": e("PROV_URL") + "/",
        "checksums_file": e("PROV_SUMS_FILE"),
        "checksums_sha256": e("PROV_SUMS_SHA"),
        "tarball": {"name": e("PROV_TARBALL"), "sha256": e("PROV_TARBALL_SHA")},
        "program_sha256": e("PROV_PROGRAM_SHA"),
        "checks": ["the checksums file matches GitHub's asset digest",
                   "the tarball matches the checksums file and GitHub's asset digest"],
        "reviewed_in": "upstream-reviewed/releases",
    },
    "build": {
        "kit_commit": e("PROV_KIT_COMMIT") or None,
        "inputs_sha256": e("PROV_FPR"),
    },
}
print(json.dumps(manifest, indent=2))
