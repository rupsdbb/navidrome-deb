# navidrome-deb

[![build](https://github.com/rupsdbb/navidrome-deb/actions/workflows/build.yml/badge.svg?branch=main)](https://github.com/rupsdbb/navidrome-deb/actions/workflows/build.yml)
[![Navidrome](https://img.shields.io/badge/Navidrome-v0.65.0-green)](https://github.com/navidrome/navidrome/releases/tag/v0.65.0)

Build and publish a Debian package of [Navidrome](https://www.navidrome.org/) for your own APT
repository. The package holds Navidrome's **official release program, unchanged**: every
build checks the release tarball against the release's checksums file and GitHub's own
digests before anything is packaged. The service is a proper Debian unit in
`/usr/lib/systemd/system`, hardened, and the package includes an nginx HTTPS site for the
web interface, the Subsonic API and the music streams.

```sh
cp config.env.example config.env && $EDITOR config.env       # once: set MAINTAINER
./build-navidrome-deb.sh --check                             # preflight: newest release, checksums, review gate
./build-navidrome-deb.sh                                     # build the newest release (this machine's architecture)
./publish-navidrome-deb.sh --init --url file:///srv/apt/navidrome \
    ~/navidrome-deb-build/out/navidrome_*.deb                # first time: creates the repository
sudo cp /srv/apt/navidrome/navidrome.sources /etc/apt/sources.list.d/   # this machine as a client
sudo apt update && sudo apt install --no-install-recommends navidrome
```

Other machines use the repository over HTTP: see "Clients on other machines" below.
`--no-install-recommends` matters on a server: Navidrome needs ffmpeg, and ffmpeg's
libraries otherwise bring desktop packages (GTK, icon themes) along.

| Package | Architecture | Contents |
|---|---|---|
| `navidrome` | amd64 / arm64 (the build machine's) | `/usr/bin/navidrome` (the release program); `navidrome.service` (user `navidrome`, no capabilities, hardened); settings `/etc/navidrome/navidrome.toml` and `/etc/default/navidrome` (written once); data folder `/var/lib/navidrome`; `navidrome-nginx` and a disabled nginx HTTPS site, with certificate issuing from your own CA and an optional renewal timer; manual pages. Depends on `ffmpeg` (transcoding). |

## Why the release program, repackaged

Navidrome publishes a `.deb` of its own, but its packaging writes the service file into
`/etc/systemd/system` at install time (the administrator's directory: dpkg does not own the
file, and upgrades never update it), runs the service unhardened, and leaves a running
Navidrome behind on removal. This kit takes the **program** from the release tarball,
unchanged, and packages it the Debian way: the unit in `/usr/lib/systemd/system`, owned by
dpkg and replaced on upgrades, a sandbox, settings files that upgrades never touch, and
clean removal.

Navidrome publishes no signatures, so the trust is in two agreeing hashes, both over HTTPS
from GitHub: the release's checksums file and the digest GitHub computes for every release
file. The program in `/usr/bin/navidrome` is byte for byte the one in the release tarball.

## Requirements

- Debian 13 (trixie) on **amd64 or arm64**; build on each architecture you install on (or
  let GitHub Actions build both: see below).
- About 150 MB free per release in the workspace. A build takes about a minute plus the
  download (~25 MB).
- A user with working `sudo` (missing tools — `dpkg-dev`, `lintian`, `help2man`, `iproute2`,
  `file`… — are installed with `apt-get`; publishing writes with `sudo install`).
- Unprivileged user namespaces (`unshare -rn`): the smoke test runs Navidrome without network.
- Network access to github.com and api.github.com (60 API requests an hour without a token:
  a build uses one or two).

## config.env

| Setting | Meaning |
|---|---|
| `MAINTAINER` | name and address in the package's control file, changelog and copyright file (required) |
| `DIST` | Debian release named in the changelog and indexed by the repository; empty: the build machine's |
| `COPYRIGHT_YEARS` | year(s) for the packaging files' copyright |
| `RELEASES_API` | GitHub API URL of Navidrome's release list |
| `DOWNLOAD_URL` | where release files are downloaded (`<DOWNLOAD_URL>/v<version>/<file>`) |
| `WORKSPACE` | build workspace (default `~/navidrome-deb-build`; `NAVIDROME_DEB_WORKSPACE` or `--workspace` override it) |
| `WATCH_NOTIFY` | command that receives the release watcher's report on standard input |
| `REPO_KEY` | fingerprint of the repository's signing key (written by `publish-navidrome-deb.sh --init`) |

## build-navidrome-deb.sh

`build-navidrome-deb.sh [VERSION] [--check] [--revision N] [--message TEXT] [--workspace DIR]
[--no-lintian] [--clean] [--accept-upstream] [--prune N]`

`VERSION` is a Navidrome release such as `0.65.0`; by default the newest stable release on
GitHub. Pre-releases and drafts are never taken.

| What | From | Verified by |
|---|---|---|
| GitHub's digests of the release files | the API's release list (`RELEASES_API`) | the release must be a published, stable release |
| `navidrome_checksums.txt` | `<DOWNLOAD_URL>/v<VERSION>/` (fetched on every build) | GitHub's digest of it |
| `navidrome_<VERSION>_linux_<amd64\|arm64>.tar.gz` | the same place | its line in the checksums file **and** GitHub's digest of it |
| the release | `upstream-reviewed/releases` | one line per accepted release with the SHA-256 of its checksums file; must match on every build |

**Review gate.** A release not yet in `upstream-reviewed/releases` stops the build (exit 3)
with the link to its release notes, and with a diff against the reviewed snapshot when one
of the upstream files the packaging depends on changed. Read them, then
`build-navidrome-deb.sh <version> --accept-upstream` and commit `upstream-reviewed/` (and
`README.md`, whose release badge it updates when this is the newest release). A release whose
checksums file changed after it was accepted is refused outright, also with
`--accept-upstream`. The snapshot, kept for the newest accepted release: the licence
(`LICENSE`), the tarball's file list, and the program's command-line options (`navidrome
--help`, which `navidrome.service` relies on); the newest accepted release must still match
it on every build. Accepting an older release (a rollback target, the start of the upgrade
test) records it in `releases` only.

**Checks before packaging:** the program is an ELF program of this architecture and reports
the expected version; its shared-library dependencies come from `dpkg-shlibdeps`;
`systemd-analyze verify` of the units (shown, not fatal); `md5sums`; manual pages generated
with help2man from `--help` (upstream ships none); **smoke test**: in a network namespace
with only loopback the program starts as the unit starts it (`--configfile`, data and music
folders of its own), serves its web interface, the first account is created through its API,
a login gives a token, the Subsonic API answers a ping, the database has been written, and
it stops cleanly on SIGTERM; Lintian with `-I --pedantic` (errors and warnings stop the
build; info and pedantic tags are shown). Override: `initial-upload-closes-no-bugs` (a
private package closes no Debian bug; reported as unused, at info level, after revision 1).

**Output:** `out/navidrome_<version>-<rev>_<arch>.deb` with `.sha256` (written only after
every check passed; the publish script requires it), `.buildinfo`, `.lintian` (the full
Lintian report) and `.provenance.json`: the upstream release and URL, the SHA-256 of the
checksums file, of the tarball and of the program, the kit commit that built it (`+dirty` if
uncommitted changes went in), the full input fingerprint and the package's SHA-256.

**Reproducible:** every timestamp in the package comes from its changelog entry, so the same
inputs give a byte-identical package. A new changelog entry is dated from `SOURCE_DATE_EPOCH`
when it is set (otherwise the current time): two builds of the same kit commit with the same
`SOURCE_DATE_EPOCH`, even in empty workspaces or on another machine, give the same `.deb`.

**Versions:** release `0.65.0` → `0.65.0-1`. Debian revision: 1 for a new release, the same
again if nothing changed, +1 for a rebuild with different inputs (packaging, kit,
`MAINTAINER`, `DIST`). Changelog and state per architecture in `state/<arch>/` of the
workspace: **keep `state/`**, or a rebuild starts again at revision 1 and the repository
refuses the different file under a published name. A workspace builds forward only: an older
release than its last build needs another workspace (`--workspace`). Every version is newer
than Navidrome's own package of the same release (`0.65.0-1` > `0.65.0`), so `apt upgrade`
replaces that package (see "Coming from Navidrome's own .deb").

**Pruning:** `--prune N` keeps, after a successful build, the N most recently built releases in
the workspace (downloads in `cache/`, unpacked files in `build/`, their packages in `out/`) and
deletes the rest. The release watcher passes `--prune 2` unless given other build options.
`state/` and `logs/` are never pruned.

## publish-navidrome-deb.sh

Adds checked `.deb` files to `/srv/apt/navidrome` (`--repo`), signs and verifies the indexes,
never replaces a pool file with different content (unless `--replace`), and
`--prune-pool N` keeps N versions per architecture (N ≥ 2, so the previous version stays for
a rollback; old files go only after the new indexes are published). `--init` creates the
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
./publish-navidrome-deb.sh --prune-pool 2 ~/navidrome-deb-build/out/navidrome_0.66.0-1_*.deb
```

On the other architecture: sync the kit (with the committed `upstream-reviewed/`), build,
copy the `.deb` and its `.sha256` to the repository host and publish them there. Revisions
are counted per architecture, so one release may be `-3` on amd64 and `-1` on arm64; apt
compares versions per architecture, so that is fine.

`watch-navidrome-releases.sh` looks for a newer stable release, builds it and never
publishes; since every new release stops for review, its usual report is "stopped for
review" with the command to run. A release is tried once (`--retry` to repeat), `--min-age
HOURS` waits until a release has been seen that long (upstream sometimes follows a release
with a fix within days), `--notify CMD` (or `WATCH_NOTIFY`) sends the report on, and options
after `--` go to the build (default `--prune 2`). A daily systemd user timer is in
`systemd/` (it expects the kit in `~/navidrome-deb`, and builds a release once it is 3 days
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
sudo apt update && sudo apt install --no-install-recommends navidrome
```

Fetch the key over a network you trust (or copy it out of band): plain HTTP does not
authenticate it.

## On the client

`apt install navidrome` creates the `navidrome` system user, `/etc/navidrome/navidrome.toml`,
`/etc/default/navidrome` and the data folder `/var/lib/navidrome` (with an empty `music/`),
and enables and starts `navidrome.service`. Then:

- Open `http://<machine>:4533/` and create the first account: it becomes the administrator.
  Until then anyone who reaches port 4533 can, so do it right away.
- Set `MusicFolder` in `/etc/navidrome/navidrome.toml` to your music (default
  `/var/lib/navidrome/music`) and restart. The library is only read: any folder the
  `navidrome` user can read works, also below `/home`.
- Navidrome listens on every address by default (upstream's choice). Behind the HTTPS site,
  `Address = "127.0.0.1"` keeps it off the network without TLS.
- Settings: `navidrome.toml`, or `ND_*` variables in `/etc/default/navidrome` (they take
  precedence). Both are written once and never changed by upgrades (not conffiles).
- A `DataFolder` elsewhere needs a `ReadWritePaths=` drop-in (`systemctl edit navidrome`); the
  jukebox mode (this machine's sound card) needs `PrivateDevices=no`: see `README.Debian`.
- HTTPS through nginx: `sudo navidrome-nginx setup-tls --name navidrome.example --ca rootCA.pem
  --ca-key rootCA-key.pem [--timer]` issues a certificate from a CA your devices trust (e.g.
  mkcert's) and enables the site; or set `SERVER_NAME`, `TLS_CERT`, `TLS_KEY` in
  `/etc/navidrome/nginx.env` and run `sudo navidrome-nginx enable`. The site forwards to
  Navidrome's own address (from `navidrome.toml` or `/etc/default/navidrome`; run `enable`
  again after changing it), unbuffered for streams and the web player's live updates, and
  refuses invalid settings, wrong certificates and site files it did not write.
- Better: keep your root CA key off the server. Make an intermediate CA for it (signed by your
  root, `pathlen:0`) and give that to `setup-tls --ca` / `--ca-key`, with the root certificate
  as `--root` (required; each new certificate is checked up to it as devices check it, before
  anything changes; `--chain` adds certificates between the two). mkcert's root can't do
  this: it is made with `pathlen:0`, so devices reject anything below an intermediate of it
  (`setup-tls` refuses). A stolen server then gives away only the intermediate.
- Each issued pair goes into its own directory under `/etc/navidrome/tls/versions/`, taken
  into use by switching one `current` symlink: a crash never pairs a new key with an old
  certificate, a pair nginx rejects is switched back, only the pair in use is kept, and the
  timer and a manual run never interleave (lock). Pairs from older package versions are
  moved into this layout by the next `renew` or `setup-tls`.
- Upgrades restart an enabled service; `systemctl disable --now navidrome` is respected.
- `apt remove` stops the service and keeps settings and data; `apt purge` also removes
  `/etc/navidrome`, `/etc/default/navidrome` and the nginx site the tool wrote. The data
  folder (database: accounts, playlists, play counts), the music and the `navidrome` user are
  never removed by the package.

Details: `/usr/share/doc/navidrome/README.Debian`, `man navidrome`, `man navidrome-nginx`.

## Coming from Navidrome's own .deb

Installing this package over Navidrome's own (`apt upgrade`, as its version is newer) keeps
`/etc/navidrome/navidrome.toml`, the `navidrome` user and the data folder, and removes the
unit Navidrome's package generated in `/etc/systemd/system`: only when it is exactly that
generated unit (a unit you wrote yourself is kept, and then overrides the package's: remove
it). Whether the service was enabled is kept. Its default music folder,
`/opt/navidrome/music`, stays as it is; `navidrome.toml` still names it unless you changed
it. `tests/upgrade-test.sh` checks this migration.

## Rollback

```sh
apt list -a navidrome                         # versions the repository has
sudo apt install navidrome=<previous version>
```

A newer Navidrome may have migrated its database in a way an older one does not understand:
stop the service and copy `/var/lib/navidrome/navidrome.db` before an upgrade you may want to
undo.

## GitHub Actions (amd64 and arm64)

`.github/workflows/build.yml` builds the package on GitHub's native amd64 and arm64 runners,
inside a `debian:trixie` container, so arm64 is checked without arm64 hardware. It runs the
same `build-navidrome-deb.sh`, so it does the same checks: checksums, review gate, smoke test
and Lintian. Each package is then tested on Debian 13: on each runner a Debian 13 container
with systemd as PID 1 (`tests/debian13-systemd.Dockerfile`) runs `tests/package-test.sh`,
`tests/upgrade-test.sh` (from the previous build, and from Navidrome's own `.deb` of the same
release), `tests/publish-test.sh`, `tests/watch-test.sh` and `tests/download-test.sh`. It
runs on pushes to `main`, on pull requests, and by hand (Actions → build → Run workflow,
optionally with a version).

- Builds are dated from the kit commit (`SOURCE_DATE_EPOCH`), and the newest release is built
  a second time in an empty workspace: the two `.deb` files must be identical.
- It builds the newest release in `upstream-reviewed/releases`, so commit an accepted
  release first; a release that is not accepted stops at the review gate there too.
- The upgrade test starts from the accepted release before it, which the workflow builds as
  well. With only one release accepted it starts from the same release repacked as revision
  0 (`tests/make-older.sh`), and the run says so in a notice.
- The release badge at the top must name the newest accepted release; the workflow fails
  otherwise.
- The packages are kept as workflow artifacts for 14 days. They are for checking, not for
  publishing: each run starts with an empty workspace, so its revision is always `-1` and its
  changelog and maintainer differ from your own builds. Publish packages built with your own
  workspace.

## Tests

- `tests/download-test.sh`: the build's download checks, review gate, drift check and the
  package it assembles, offline (a local stand-in for GitHub and stand-in release tarballs;
  the stand-in program is never run).
- `tests/watch-test.sh`: the release watcher and the release list, offline.
- `tests/publish-test.sh`: the publish script against a throw-away repository and apt keyring
  (sudo; signs with `REPO_KEY`, so run `publish-navidrome-deb.sh --init` first): what it
  accepts and refuses, an architecture-`all` package, pruning, a publish stopped after each
  stage, and the signing key: backup, restore, refusal without the key, and extending an
  expiring key.
- `tests/package-test.sh <deb>`: install (the unit in `/usr/lib`, owned by dpkg, started; the
  sandbox; settings written once), the first account, a library scan, streaming and
  transcoding, reinstall while enabled and disabled; the HTTPS site (refusals, HTTPS to the
  web interface and the Subsonic API, a stream and server-sent events through nginx, HSTS,
  redirect, forwarding to the address from `navidrome.toml` and `/etc/default/navidrome`, a
  foreign site file), `setup-tls` and renewal (with a throw-away CA, also from intermediates
  one and two levels deep with the root key away; refusing a missing or wrong `--root` and a
  `pathlen:0` root as mkcert makes), renewal failures that must keep the pair in use (wrong
  CA key, nginx rejecting the site, a concurrent run, an interrupted run), the move from the
  older flat layout, `enable` without openssl; remove and purge. **Test machine only**: needs
  port 4533 and 127.0.0.1:8443/8080 free.
- `tests/upgrade-test.sh <old.deb> <new.deb>`: an upgrade as a client sees it, through a
  throw-away signed repository, from an older build or from Navidrome's own `.deb`
  (`tests/fetch-upstream-deb.sh <version> <dir>` downloads and checks it): account, library,
  an edit of `navidrome.toml`, a systemd drop-in and the HTTPS site survive, the service runs
  the new program from the package's unit, the old version stays available. **Test machine
  only.**
- `tests/nd.sh`: the small Navidrome API client the tests use.
- `tests/debian13-systemd.Dockerfile`: a Debian 13 test machine with systemd, for running the
  tests above in a container (the workflow's; locally with docker or podman, see the file).

## Licence

The kit: GPL-3.0-or-later. Navidrome: GPL-3.0 (see the package's `copyright` file).
