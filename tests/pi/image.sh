#!/usr/bin/env bash
# Get the current Raspberry Pi OS Lite (64-bit) and unpack it as a disk image
# with some free space. Shared by e2e.sh and vm.sh in this folder.
#
#   tests/pi/image.sh url              print the address of the current release
#   tests/pi/image.sh fetch DIR        download it to DIR (skipped if it's there), check it
#   tests/pi/image.sh unpack DIR IMG   unpack the download to IMG, grown to 8 GB (needs root)
set -euo pipefail
LATEST=https://downloads.raspberrypi.com/raspios_lite_arm64_latest

case "${1:-}" in
  url) curl -fsSLI --retry 5 -o /dev/null -w '%{url_effective}\n' "$LATEST" ;;
  fetch)
    mkdir -p "$2"
    url=$("$0" url)
    cd "$2"
    curl -fsSL --retry 5 -o sha256 "$url.sha256"
    [ -f "${url##*/}" ] || curl -fsSL --retry 5 -o "${url##*/}" "$url"
    sha256sum -c sha256
    ;;
  unpack)
    xz -dc -T0 "$2"/*.img.xz > "$3"
    truncate -s 8G "$3"   # QEMU wants a power of two, like a real card
    parted -s "$3" resizepart 2 100%
    loop=$(losetup -fP --show "$3")
    e2fsck -fp "${loop}p2" || [ $? -le 1 ]
    resize2fs "${loop}p2"
    losetup -d "$loop"
    ;;
  *) sed -n '2,/^set /s/^# \{0,1\}//p' "$0" >&2; exit 2 ;;
esac
