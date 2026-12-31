#!/usr/bin/env bash
# Run tests/e2e.sh inside Raspberry Pi OS, with the versions of bash, exiftool,
# rclone and the card tools that the Pi gets. Needs root and an arm64 machine.
#
#   sudo tests/pi/e2e.sh IMG      IMG from tests/pi/image.sh; it is changed
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
LOOP=$(losetup -fP --show "$1")
OS=$(mktemp -d)
cleanup() {
  umount -R "$OS" || true
  losetup -d "$LOOP"
  rmdir "$OS"
}
trap cleanup EXIT

mount "${LOOP}p2" "$OS"
for d in dev proc sys; do mount --rbind "/$d" "$OS/$d"; mount --make-rslave "$OS/$d"; done
mount -t tmpfs tmpfs "$OS/tmp"
rm -f "$OS/etc/resolv.conf"
cp -L /etc/resolv.conf "$OS/etc/resolv.conf"
mkdir "$OS/root/repo"
cp -a "$ROOT/." "$OS/root/repo/"

# shellcheck disable=SC2016  # expanded inside the chroot
chroot "$OS" bash -euc '
  . /etc/os-release
  export DEBIAN_FRONTEND=noninteractive
  apt-get update -qq
  apt-get install -y -qq libimage-exiftool-perl rclone exfatprogs dosfstools >/dev/null
  echo "$PRETTY_NAME, $(rclone version | head -n1), exiftool $(exiftool -ver)"
  /root/repo/tests/e2e.sh'
