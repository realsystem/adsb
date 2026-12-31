# A machine for the role tests: systemd, SSH, sudo with a password, and Docker unless WITH_DOCKER=0.
FROM ubuntu:26.04
ARG WITH_DOCKER=1
RUN apt-get update -qq \
 && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq --no-install-recommends \
      systemd systemd-sysv udev dbus openssh-server sudo python3 ca-certificates iproute2 iptables \
      $([ "$WITH_DOCKER" = 0 ] || echo docker.io docker-compose-v2) >/dev/null \
 && rm -rf /var/lib/apt/lists/* \
# The kernel, its devices and its settings belong to the host of this container.
 && systemctl mask systemd-udevd.service systemd-udevd-control.socket systemd-udevd-kernel.socket \
      systemd-udev-trigger.service systemd-sysctl.service systemd-modules-load.service systemd-binfmt.service \
      systemd-logind.service systemd-resolved.service systemd-networkd.service getty.target \
      proc-sys-fs-binfmt_misc.automount sys-kernel-debug.mount sys-kernel-config.mount \
 && useradd -m -s /bin/bash -G sudo tester && echo 'tester:made-up-password' | chpasswd
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
