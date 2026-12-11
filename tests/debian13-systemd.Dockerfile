# SPDX-License-Identifier: GPL-3.0-or-later
# A Debian 13 test machine with systemd as PID 1, for the tests that install the packages
# (package-test.sh, upgrade-test.sh, publish-test.sh), with nginx and ffmpeg preinstalled
# (both packages' dependencies) and what download-test.sh's builds need.
# Run it privileged, e.g.
#   docker build -t navidrome-deb-test -f tests/debian13-systemd.Dockerfile tests
#   docker run -d --name ndt --privileged --cgroupns=host -v /sys/fs/cgroup:/sys/fs/cgroup:rw \
#     -v "$PWD:/kit" navidrome-deb-test
#   until docker exec ndt systemctl is-system-running | grep -qE 'running|degraded'; do sleep 1; done
#   docker exec ndt bash /kit/tests/package-test.sh ...
# (podman: podman run -d --name ndt --systemd=always --privileged -v "$PWD:/kit" navidrome-deb-test)
FROM debian:trixie
RUN apt-get update && DEBIAN_FRONTEND=noninteractive apt-get install -y --no-install-recommends \
      systemd systemd-sysv dbus sudo adduser procps ca-certificates curl \
      gnupg gpg-agent gpgv dpkg-dev apt-utils python3 file help2man \
      nginx openssl iproute2 ffmpeg \
    # (lists are kept: the tests install the packages, which pull nothing else, with apt)
    # Debian's container images forbid package scripts to start services (policy-rc.d
    # exit 101); a real machine has no such file, and the tests check that the packages'
    # scripts start and restart services.
    && rm -f /usr/sbin/policy-rc.d \
    && systemctl mask systemd-logind.service getty.target console-getty.service \
         systemd-networkd-wait-online.service
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
