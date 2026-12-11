# navidrome-deb

[![build](https://github.com/rupsdbb/navidrome-deb/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/rupsdbb/navidrome-deb/actions/workflows/build.yml)
[![Navidrome](https://img.shields.io/badge/Navidrome-v0.65.0-green)](https://github.com/navidrome/navidrome/releases/tag/v0.65.0)

Publish [Navidrome](https://www.navidrome.org/) in your own APT repository, with an nginx
HTTPS site for it. Navidrome ships its own Debian package; this kit publishes **that package,
unchanged**, after checking it against the release's checksums file and GitHub's own
digests, and adds **navidrome-nginx**, a small package of its own for the HTTPS site.

```sh
cp config.env.example config.env && $EDITOR config.env       # once: set MAINTAINER
./build-navidrome-deb.sh --check                             # preflight: newest release, checksums, review gate
./build-navidrome-deb.sh                                     # fetch it (this machine's architecture), build navidrome-nginx
./publish-navidrome-deb.sh --init --url file:///srv/apt/navidrome \
    ~/navidrome-deb-build/out/navidrome_*.deb ~/navidrome-deb-build/out/navidrome-nginx_*_all.deb
sudo cp /srv/apt/navidrome/navidrome.sources /etc/apt/sources.list.d/   # this machine as a client
sudo apt update && sudo apt install navidrome navidrome-nginx
```

Other machines use the repository over HTTP: see "Clients on other machines" below.

| Package | Architecture | Contents |
|---|---|---|
| `navidrome` | amd64 / arm64 | Navidrome's own `.deb` from its GitHub release, unchanged: `/usr/bin/navidrome`, the configuration file `/etc/navidrome/navidrome.toml`, the `navidrome` user; its postinst generates and enables `navidrome.service` (`navidrome service install`). Depends on `ffmpeg` (transcoding). |
| `navidrome-nginx` | all | `navidrome-nginx` (manages the site), the site template, its settings `/etc/navidrome-nginx/nginx.env`, certificate issuing from your own CA and an optional renewal timer (`navidrome-tls-renew.timer`), a manual page. The site is disabled until set up. |

## Why Navidrome's own package

Navidrome publishes a `.deb` for each architecture with every release. Republishing exactly
that file keeps it what Navidrome built and released, and anyone can compare it with the
release (its SHA-256 is in `navidrome_checksums.txt`). This kit never rebuilds, edits,
installs or runs it while building: it reads it and checks it. What the package does on a
client (its user, its generated service, its default settings) is Navidrome's packaging;
the kit records that packaging and stops when it changes (see "Review gate").

Navidrome publishes no signatures, so the trust is in two agreeing hashes, both over HTTPS
from GitHub: the release's checksums file and the digest GitHub computes for every release
file.

## Requirements

- Debian 13 (trixie); clients on **amd64 or arm64**. Navidrome's package for either
  architecture can be fetched on any machine (`--arch`), since nothing is compiled.
- About 100 MB free per release and architecture in the workspace.
- A user with working `sudo` (missing tools — `dpkg-dev`, `lintian`, `help2man`, `file`… —
  are installed with `apt-get`; publishing writes with `sudo install`).
- Network access to github.com and api.github.com (60 API requests an hour without a token:
  a build uses one or two).

## config.env

| Setting | Meaning |
|---|---|
| `MAINTAINER` | name and address in navidrome-nginx's control file, changelog and copyright file (required) |
| `DIST` | Debian release named in navidrome-nginx's changelog and indexed by the repository; empty: the build machine's |
| `COPYRIGHT_YEARS` | year(s) for navidrome-nginx's copyright |
| `RELEASES_API` | GitHub API URL of Navidrome's release list |
| `DOWNLOAD_URL` | where release files are downloaded (`<DOWNLOAD_URL>/v<version>/<file>`) |
| `WORKSPACE` | build workspace (default `~/navidrome-deb-build`; `NAVIDROME_DEB_WORKSPACE` or `--workspace` override it) |
| `WATCH_NOTIFY` | command that receives the release watcher's report on standard input |
| `REPO_KEY` | fingerprint of the repository's signing key (written by `publish-navidrome-deb.sh --init`) |

## build-navidrome-deb.sh

`build-navidrome-deb.sh [VERSION] [--arch ARCH] [--check] [--accept-upstream] [--message TEXT]
[--workspace DIR] [--no-lintian] [--clean] [--prune N]`

`VERSION` is a Navidrome release such as `0.65.0`; by default the newest stable release on
GitHub. Pre-releases and drafts are never taken. `--arch` fetches the package of another
architecture (default: this machine's).

| What | From | Verified by |
|---|---|---|
| GitHub's digests of the release files | the API's release list (`RELEASES_API`) | the release must be a published, stable release |
| `navidrome_checksums.txt` | `<DOWNLOAD_URL>/v<VERSION>/` (fetched on every build) | GitHub's digest of it |
| `navidrome_<VERSION>_linux_<amd64\|arm64>.deb` | the same place | its line in the checksums file **and** GitHub's digest of it |
| the package | — | reads back completely; package `navidrome`, version `VERSION`, the architecture asked for; `/usr/bin/navidrome` is an ELF program of that architecture |
| the release | `upstream-reviewed/releases` | one line per accepted release with the SHA-256 of its checksums file; must match on every build |

**Review gate.** A release not yet in `upstream-reviewed/releases` stops the build (exit 3)
with the link to its release notes, and with a diff of its packaging against the reviewed
snapshot if that changed. Read them, then `build-navidrome-deb.sh <version> --accept-upstream`
and commit `upstream-reviewed/` (and `README.md`, whose release badge it updates when this is
the newest release). A release whose checksums file changed after it was accepted is refused
outright, also with `--accept-upstream`.

The snapshot (in `upstream-reviewed/`) is the packaging of the newest accepted release, as
read from its `.deb`: the control fields (without version, architecture and size), the
maintainer scripts, the conffiles, the file list and the shipped `navidrome.toml`. The
newest accepted release must still match it on every build (exit 3 otherwise): the
README, navidrome-nginx and the tests rely on what it does (the `navidrome` user, the
generated `navidrome.service`, `/etc/navidrome/navidrome.toml`). Accepting an older release
(a rollback target, the start of the upgrade test) records it in `releases` only.

**navidrome-nginx** is built in the same run: assembled from `packaging/`, a manual page
generated with help2man from the tool's `--help`, `systemd-analyze verify` of its units
(shown, not fatal), `md5sums`, and Lintian with `-I --pedantic` (errors and warnings stop
the build; it has no overrides). It is a native package numbered `1.N`: the same number
again when nothing that goes into it changed (packaging files, the build script's
navidrome-nginx part, `MAINTAINER`, `DIST`, `COPYRIGHT_YEARS`), the next one otherwise, with a
changelog entry (`--message` adds a bullet). Its state is in `state/nginx/` of the workspace:
**keep `state/`**, or a rebuild starts again at 1.0 and the repository refuses the different
file under a published name.

**Output** in `out/`:
- `navidrome_<version>_<arch>.deb`: Navidrome's file, byte for byte, with `.sha256` (written
  only after every check passed; the publish script requires it) and `.provenance.json`
  (release, URL, the checksums file's SHA-256, the program's SHA-256, the checks, the kit
  commit).
- `navidrome-nginx_1.N_all.deb` with `.sha256`, `.buildinfo`, `.lintian` and
  `.provenance.json` (kit commit, `+dirty` if uncommitted changes went in, and its input
  fingerprint).

**Reproducible:** every timestamp in navidrome-nginx comes from its changelog entry, so the
same inputs give a byte-identical package. A new entry is dated from `SOURCE_DATE_EPOCH` when
it is set (otherwise the current time): two builds of the same kit commit with the same
`SOURCE_DATE_EPOCH`, even in empty workspaces or on another machine, give the same `.deb`.

**Pruning:** `--prune N` keeps, after a successful build, the N most recently fetched releases
in the workspace (downloads in `cache/`, Navidrome's packages in `out/`) and the N newest
navidrome-nginx versions in `out/`. The release watcher passes `--prune 2` unless given other
build options. `state/` and `logs/` are never pruned.

## publish-navidrome-deb.sh

Adds checked `.deb` files to `/srv/apt/navidrome` (`--repo`), signs and verifies the indexes,
never replaces a pool file with different content (unless `--replace`), and
`--prune-pool N` keeps N versions per package and architecture (N ≥ 2, so the previous
version stays for a rollback; old files go only after the new indexes are published).
navidrome-nginx (architecture `all`) is listed for both architectures. `--init` creates the
layout and a signing key (recorded as `REPO_KEY`; back it up: see "Signing key" below) and
puts `navidrome.sources` and the public key in the repository root. See
`./publish-navidrome-deb.sh --help`.

**Interrupted publishing.** New pool files are copied first, then the indexes, each also under
`by-hash/SHA256/` and `by-hash/SHA512/<checksum>`, and the signed `Release` files last
(`InRelease` last of all). Every file is written under a temporary `.new` name and renamed.
An apt client over HTTP fetches the indexes the `InRelease` it read names, by their checksum,
so if publishing stops at any point it still sees the old repository or the new one, never a
mix; the next publish removes the leftover `.new` files and finishes.
`tests/publish-test.sh` stops a publish after each stage and checks exactly that. A `file://`
source (the publishing machine itself) is the exception: apt reads its plain index names, so
between an interrupted publish and the next one `apt update` there reports a hash mismatch.

## Signing key

The repository is signed with a GPG key in the publishing user's keyring (`REPO_KEY` in
`config.env`). `--init` generates it without a passphrase, so publishing can run unattended:
protect that account. It expires after 5 years.

**Back it up** once, and keep the file offline (an encrypted USB stick, a password manager);
it is the only copy of the private key:

```sh
gpg --armor --export-secret-keys <REPO_KEY> > navidrome-repo-key.asc
```

**Restore** on a new or reinstalled publishing machine: copy the kit with its `config.env`,
then

```sh
gpg --import navidrome-repo-key.asc
./publish-navidrome-deb.sh --init --url <the URL clients use>   # installs the apt keyring here
```

**Expiry.** The publish script warns from 180 days before the key expires and refuses once it
has. Clients check expiry against their own copy of the public key, so extending it means
giving them the new copy before the old date:

```sh
gpg --quick-set-expire <REPO_KEY> 5y
./publish-navidrome-deb.sh --init       # refreshes this machine's keyring and the key file in the repository
# on each client (the key file named in its navidrome.sources, Signed-By:)
curl -fsSL http://<host>/navidrome/navidrome-archive-keyring.gpg | sudo tee /etc/apt/keyrings/navidrome-archive-keyring.gpg >/dev/null
```

**A new key** (the old one lost or compromised) cannot be introduced without a break: remove
`REPO_KEY` from `config.env` and the old key file
(`/etc/apt/keyrings/navidrome-archive-keyring.gpg`) on the publishing machine, run `--init`
(it makes a new key), and give every client the new key file as above.

## Releasing a new version

```sh
./watch-navidrome-releases.sh --check          # or: wait for the timer's report
./build-navidrome-deb.sh 0.66.0                # stops for review: read the release notes
./build-navidrome-deb.sh 0.66.0 --accept-upstream
git add upstream-reviewed README.md && git commit -m "Accept Navidrome 0.66.0"
./build-navidrome-deb.sh 0.66.0 --arch arm64   # the other architecture, on the same machine
./publish-navidrome-deb.sh --prune-pool 2 ~/navidrome-deb-build/out/navidrome_0.66.0_*.deb \
    ~/navidrome-deb-build/out/navidrome-nginx_*_all.deb
```

Publishing a navidrome-nginx version that is already in the pool is a no-op.

`watch-navidrome-releases.sh` looks for a newer stable release, runs the build and never
publishes; since every new release stops for review, its usual report is "stopped for
review" with the command to run. A release is tried once (`--retry` to repeat), `--min-age
HOURS` waits until a release has been seen that long (upstream sometimes follows a release
with a fix within days), `--notify CMD` (or `WATCH_NOTIFY`) sends the report on, and options
after `--` go to the build (default `--prune 2`). A daily systemd user timer is in
`systemd/` (it expects the kit in `~/navidrome-deb`, and fetches a release once it is 3 days
old: `--min-age 72`):

```sh
mkdir -p ~/.config/systemd/user && cp systemd/navidrome-deb-watch.* ~/.config/systemd/user/
systemctl --user daemon-reload && systemctl --user enable --now navidrome-deb-watch.timer
sudo loginctl enable-linger "$USER"    # run without a login session
```

## Clients on other machines

Serve the repository's parent directory (`/srv/apt`) over HTTP (nginx:
`location /navidrome/ { alias /srv/apt/navidrome/; }`), run
`publish-navidrome-deb.sh --init --url http://<host>/navidrome` once more (it prints the
client commands), then on each client:

```sh
curl -fsSL http://<host>/navidrome/navidrome.sources | sudo tee /etc/apt/sources.list.d/navidrome.sources >/dev/null
K=$(sed -n 's/^Signed-By: *//p' /etc/apt/sources.list.d/navidrome.sources)   # where apt expects the key
sudo install -d "$(dirname "$K")"
curl -fsSL "http://<host>/navidrome/$(basename "$K")" | sudo tee "$K" >/dev/null
sudo apt update && sudo apt install navidrome navidrome-nginx
```

Fetch the key over a network you trust (or copy it out of band): plain HTTP does not
authenticate it.

## On the client

**Navidrome** (its own package; what it does, as the tests check it):

- `apt install navidrome` creates the `navidrome` user, `/etc/navidrome/navidrome.toml`
  (a conffile: `DataFolder = "/var/lib/navidrome"`, `MusicFolder = "/opt/navidrome/music"`)
  and generates and enables `navidrome.service`, **without starting it**:
  `sudo systemctl start navidrome`, then open `http://<machine>:4533/` and create the first
  (administrator) account. Until then, anyone who reaches port 4533 can.
- Navidrome listens on all addresses, port 4533, unless `Address` / `Port` in
  `navidrome.toml` say otherwise; settings: `navidrome.toml`, or `ND_*` variables in
  `/etc/sysconfig/navidrome` (the service's environment file). Restart after a change.
- Upgrades stop and start the service (its package does this with `navidrome service stop`
  and `start`). An edited `navidrome.toml` is kept; if a new release also changes it, dpkg
  asks.
- To remove it, **stop it first**: `sudo systemctl disable --now navidrome`, then
  `sudo apt purge navidrome`. Its package deletes the service it generated but does not stop
  a running Navidrome, which would otherwise keep running without a unit file. The library
  database in `/var/lib/navidrome` and the music stay.

**navidrome-nginx**:

- `sudo navidrome-nginx setup-tls --name navidrome.example --ca rootCA.pem --ca-key
  rootCA-key.pem [--timer]` issues a certificate from a CA your devices trust (e.g.
  mkcert's) and enables the site; or set `SERVER_NAME`, `TLS_CERT`, `TLS_KEY` in
  `/etc/navidrome-nginx/nginx.env` and run `sudo navidrome-nginx enable`.
- The site forwards to Navidrome's own address (`Address`/`Port` in `navidrome.toml`, or
  `ND_ADDRESS`/`ND_PORT` in `/etc/sysconfig/navidrome`; all addresses become 127.0.0.1); run
  `navidrome-nginx enable` again after changing them. With the site in place,
  `Address = "127.0.0.1"` keeps Navidrome off the network without TLS.
- Streams and the web player's live updates (`/api/events`) pass through unbuffered; idle
  connections stay open for an hour.
- `enable` refuses, and leaves nginx as it was, on invalid settings, a missing, expired or
  mismatched certificate, a site file it did not write, or a configuration `nginx -t`
  rejects. `navidrome-nginx status` shows the state.
- `apt remove navidrome-nginx` leaves the site serving; `apt purge` disables and deletes the
  site, the certificates `setup-tls` issued and `/etc/navidrome-nginx`.

Details: `man navidrome-nginx`, `/usr/share/doc/navidrome-nginx/README.Debian`.

## Rollback

```sh
apt list -a navidrome                         # versions the repository has
sudo apt install navidrome=<previous version>
```

A newer Navidrome may have migrated its database (`/var/lib/navidrome/navidrome.db`) in a
way an older one does not understand: stop the service and copy the database before an
upgrade you may want to undo.

## GitHub Actions (amd64 and arm64)

`.github/workflows/build.yml` runs the build on GitHub's native amd64 and arm64 runners,
inside a `debian:trixie` container: the same `build-navidrome-deb.sh`, so the same checks
(checksums, digests, package contents, review gate) and Lintian. Each architecture's packages
are then tested on Debian 13: a container with systemd as PID 1
(`tests/debian13-systemd.Dockerfile`) runs `tests/package-test.sh`, `tests/upgrade-test.sh`,
`tests/publish-test.sh`, `tests/watch-test.sh` and `tests/download-test.sh`. It runs on pushes
to `main`, on pull requests, and by hand (Actions → build → Run workflow, optionally with a
version).

- navidrome-nginx is dated from the kit commit (`SOURCE_DATE_EPOCH`) and built a second time
  in an empty workspace: the two `.deb` files must be identical.
- It fetches the newest release in `upstream-reviewed/releases`, so commit an accepted
  release first; a release that is not accepted stops at the review gate there too.
- The upgrade test starts from the accepted release before it, which the workflow fetches as
  well. With only one release accepted it starts from the same package with the version
  `<version>~older` (`tests/make-older.sh`), and the run says so in a notice.
- The release badge at the top must name the newest accepted release; the workflow fails
  otherwise.
- The packages are kept as workflow artifacts for 14 days, for checking. Publish packages
  from your own workspace: there navidrome-nginx's version follows your own builds.

## Tests

- `tests/download-test.sh`: the build's download checks, review gate, drift check and
  outputs, offline (a local stand-in for GitHub and stand-in packages; no network).
- `tests/watch-test.sh`: the release watcher and the release list, offline.
- `tests/publish-test.sh`: the publish script against a throw-away repository and apt keyring
  (sudo; signs with `REPO_KEY`, so run `publish-navidrome-deb.sh --init` first): what it
  accepts and refuses, an architecture-`all` package, pruning, a publish stopped after each
  stage, and the signing key: backup, restore, refusal without the key, and extending an
  expiring key.
- `tests/package-test.sh <navidrome.deb> <navidrome-nginx.deb>`: install, the generated
  service, the first account, a library scan, streaming and transcoding, reinstall; the
  site's refusals, HTTPS to the web interface and the Subsonic API, a stream and server-sent
  events through nginx, HSTS, redirect, forwarding to the address from `navidrome.toml` and
  from the environment file, a foreign site file, `setup-tls` and renewal; remove and purge.
  **Test machine only**: needs port 4533 and 127.0.0.1:8443/8080 free.
- `tests/upgrade-test.sh <old.deb> <new.deb> <navidrome-nginx.deb>`: an upgrade as a client
  sees it, through a throw-away signed repository: account, library, an edit of
  `navidrome.toml` and the HTTPS site survive, the service runs the new program, the old
  version stays available. **Test machine only.**
- `tests/nd.sh`: the small Navidrome API client the tests use.

## Licence

The kit and navidrome-nginx: GPL-3.0-or-later. Navidrome: GPL-3.0 (its package is
republished unchanged).
