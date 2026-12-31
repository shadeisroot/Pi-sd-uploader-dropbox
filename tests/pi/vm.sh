#!/usr/bin/env bash
# Test the whole appliance on an emulated Raspberry Pi 3 Model B running the
# real Raspberry Pi OS: install, put a card in, watch the light, pull the card
# out, reboot, uninstall. The card is a USB drive that is plugged in and pulled
# out while the Pi runs, so the real udev rule and systemd services do the work.
# The LEDs are read back from the Pi's GPIO pins. "Dropbox" is a folder on the
# Pi. Needs root, an arm64 machine, qemu-system-arm and the
# tools that .github/workflows/raspberry-pi.yml installs. Takes about 15 minutes.
#
#   sudo tests/pi/vm.sh IMG       IMG from tests/pi/image.sh; it is changed
#
# Not covered: a real Dropbox login, the real card reader, the LED wiring, and
# starting from an SD card.
set -euo pipefail
ROOT=$(cd "$(dirname "$0")/../.." && pwd)
IMG=$(readlink -f "$1")
T=$(mktemp -d)
QEMU=""
FAILS=0

step() { printf '\n\033[1m%s\033[0m (%s s)\n' "$*" "$SECONDS"; }
pass() { printf '  \033[32m✓\033[0m %s\n' "$1"; }
fail() { printf '  \033[31m✗\033[0m %s\n' "$1"; FAILS=$((FAILS + 1)); }
check() { local what=$1; shift; if "$@"; then pass "$what"; else fail "$what"; fi; }

SSH=(ssh -i "$T/key" -p 2222 -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null
  -o LogLevel=ERROR -o ConnectTimeout=45 -o ServerAliveInterval=15 -o ServerAliveCountMax=8 root@127.0.0.1)
pi() { "${SSH[@]}" "$@"; }

diagnose() {
  echo "--- serial console (end)"; grep -aE "Booting Linux|panic|Oops" "$T/serial.log"; tail -n 150 "$T/serial.log" || true
  echo "--- on the Pi"
  timeout 90 "${SSH[@]}" 'sd-uploader status; systemctl --failed --no-pager; ls /dev/sd*
    journalctl -b --no-pager -o short-monotonic -u "sd-uploader*" | tail -n 80
    dmesg | grep -iE "usb|sd[a-z]|gpio" | tail -n 40' || true
}
cleanup() {
  rc=$?
  trap - EXIT
  set +e
  if [ "$rc" != 0 ]; then diagnose; fi
  [ -n "$QEMU" ] && kill "$QEMU" && wait "$QEMU"
  mountpoint -q "$T/os" && umount -R "$T/os"
  mountpoint -q "$T/card" && umount "$T/card"
  losetup -j "$IMG" -O NAME -n | xargs -r losetup -d
  rm -rf "$T"
  exit "$rc"
}
trap cleanup EXIT

# --- The camera cards ------------------------------------------------------------
JPEG='/9j/4AAQSkZJRgABAQEASABIAAD/2wBDAP//////////////////////////////////////////////////////////////////////////////////////wgALCAABAAEBAREA/8QAFBABAAAAAAAAAAAAAAAAAAAAAP/aAAgBAQABPxA='
with_card() {   # with_card NAME COMMAND...: run a command with the card mounted at $T/card
  local loop rc=0
  loop=$(losetup -fP --show "$T/$1.img")
  mkdir -p "$T/card"
  mount -o iocharset=utf8 "${loop}p1" "$T/card"
  shift
  "$@" || rc=$?
  umount "$T/card"
  losetup -d "$loop"
  return "$rc"
}
fill_card() {
  local d="$T/card/DCIM/100CANON" n
  mkdir -p "$d"
  for n in 1 2 3; do
    base64 -d <<< "$JPEG" > "$d/IMG_000$n.JPG"
    exiftool -q -overwrite_original -DateTimeOriginal="2026:07:1$n 10:00:00" -Artist="$1" "$d/IMG_000$n.JPG"
  done
  head -c 25M /dev/urandom > "$d/MVI_0004.MOV"   # big enough to pull the card halfway
  touch -d '2026-08-02 12:00' "$d/MVI_0004.MOV"
  echo 'camera notes' > "$T/card/NOTES.TXT"
}
make_card() {   # make_card NAME vfat|exfat
  local loop
  truncate -s 128M "$T/$1.img"
  echo 'type=c' | sfdisk -q "$T/$1.img"
  loop=$(losetup -fP --show "$T/$1.img")
  "mkfs.$2" "${loop}p1" >/dev/null
  losetup -d "$loop"
  with_card "$1" fill_card "$1"
}
list_card() { (cd "$T/card" && find . -type f -exec sha256sum {} + | sort); }
photos_left() { find "$T/card/DCIM" -type f | wc -l; }

# --- The Pi --------------------------------------------------------------------------
monitor() { echo "$1" | socat -t 3 - "UNIX-CONNECT:$T/monitor" >> "$T/monitor.log"; }
insert() {
  monitor "drive_add 0 if=none,id=card,format=raw,file=$T/$1.img"
  monitor "device_add usb-storage,id=reader,drive=card,removable=on"
}
pull() { monitor "device_del reader"; sleep 2; }
state() { pi cat /run/sd-uploader/state 2>/dev/null || echo unknown; }
wait_state() {  # wait_state STATE SECONDS
  local end=$((SECONDS + $2))
  while [ "$SECONDS" -lt "$end" ]; do
    [ "$(state)" = "$1" ] && return 0
    sleep 1
  done
  echo "    still $(state) after $2 s"
  return 1
}
wait_boot() {   # wait until SSH answers with another boot than $1
  local end=$((SECONDS + 420)) id
  while [ "$SECONDS" -lt "$end" ]; do
    kill -0 "$QEMU" || { echo "QEMU stopped" >&2; return 1; }
    id=$(pi cat /proc/sys/kernel/random/boot_id 2>/dev/null) && [ "$id" != "$1" ] && return 0
    sleep 5
  done
  echo "the Pi didn't come up" >&2
  return 1
}
# light: which LEDs were on, off or blinking, from 30 readings of the GPIO pins.
light() {
  # shellcheck disable=SC2016  # expanded on the Pi
  pi 'for i in $(seq 30); do pinctrl get 17,22,23; sleep 0.07; done' | awk '
    / op / { n = $1 + 0; seen[n] = 1; if (/ hi /) hi[n] = 1; if (/ lo /) lo[n] = 1 }
    END { split("17 red 22 green 23 blue", a, " ")
      for (i = 1; i < 6; i += 2) { p = a[i]
        printf "%s%s=%s", (i > 1 ? " " : ""), a[i + 1], !seen[p] ? "unset" : hi[p] && lo[p] ? "blink" : hi[p] ? "on" : "off" } }'
}
light_is() { local l; l=$(light); [ "$l" = "$1" ] || { echo "    light: $l"; return 1; }; }
log_has() { pi sd-uploader logs | grep -q -- "$1"; }

step "Preparing Raspberry Pi OS and two camera cards"
ssh-keygen -q -t ed25519 -N '' -f "$T/key"
mkdir "$T/os"
LOOP=$(losetup -fP --show "$IMG")
mount "${LOOP}p2" "$T/os"
mount "${LOOP}p1" "$T/os/boot/firmware"
cp "$T/os/boot/firmware/kernel8.img" "$T/"
# The Pi's own USB driver (dwc_otg) crashes in QEMU, so use the other one that
# comes with Raspberry Pi OS (dwc2). Same as dtoverlay=dwc2,dr_mode=host.
cp "$T/os/boot/firmware/bcm2710-rpi-3-b.dtb" "$T/pi3.dtb"
fdtput -t s "$T/pi3.dtb" /soc/usb@7e980000 compatible brcm,bcm2835-usb
fdtput -t s "$T/pi3.dtb" /soc/usb@7e980000 dr_mode host
# The Pi's firmware fills in the board revision, and gpiozero needs it: 3 Model B v1.2.
fdtput -p -t x "$T/pi3.dtb" /system linux,revision a02082
# What Raspberry Pi Imager would set up: SSH, and no first-boot questions.
install -d -m 700 "$T/os/root/.ssh"
install -m 600 "$T/key.pub" "$T/os/root/.ssh/authorized_keys"
ssh-keygen -q -A -f "$T/os"
mkdir -p "$T/os/etc/cloud"
touch "$T/os/etc/cloud/cloud-init.disabled"
ln -sf /usr/lib/systemd/system/ssh.service "$T/os/etc/systemd/system/multi-user.target.wants/ssh.service"
for u in userconfig regenerate_ssh_host_keys sshswitch; do ln -sf /dev/null "$T/os/etc/systemd/system/$u.service"; done
# A network cable to QEMU. Raspberry Pi OS would treat this USB network card as
# a computer that wants to share the Pi's connection.
install -m 600 /dev/stdin "$T/os/etc/NetworkManager/system-connections/qemu.nmconnection" <<'END'
[connection]
id=qemu
type=ethernet
autoconnect-priority=999
[ipv4]
method=manual
address1=10.0.2.15/24,10.0.2.2
dns=10.0.2.3
[ipv6]
method=disabled
END
ln -sf /dev/null "$T/os/etc/systemd/system/rpi-usb-gadget-ics.service"
echo "In the image: machine-id '$(cat "$T/os/etc/machine-id")', waiting for the network: $(ls "$T/os/etc/systemd/system/network-online.target.wants" 2>&1)"
# No background maintenance on this slow machine.
for u in fstrim apt-daily apt-daily-upgrade man-db dpkg-db-backup logrotate; do ln -sf /dev/null "$T/os/etc/systemd/system/$u.timer"; done
# QEMU restarts the Pi as soon as systemd touches the hardware watchdog.
mkdir -p "$T/os/etc/systemd/system.conf.d"
printf '[Manager]\nRuntimeWatchdogSec=off\nRebootWatchdogSec=off\n' > "$T/os/etc/systemd/system.conf.d/zz-qemu.conf"
mkdir "$T/os/root/repo"
cp -a "$ROOT/." "$T/os/root/repo/"
# Download the packages here: the emulated Pi's network is slow. install.sh installs them.
mount --rbind /dev "$T/os/dev"
mount --make-rslave "$T/os/dev"
mount -t proc proc "$T/os/proc"
mv "$T/os/etc/resolv.conf" "$T/os/etc/resolv.conf.pi" 2>/dev/null || true
cp -L /etc/resolv.conf "$T/os/etc/resolv.conf"
chroot "$T/os" bash -c 'apt-get update -qq && apt-get install -y -qq --download-only \
  libimage-exiftool-perl rclone exfatprogs python3-gpiozero' >/dev/null
rm "$T/os/etc/resolv.conf"
mv "$T/os/etc/resolv.conf.pi" "$T/os/etc/resolv.conf" 2>/dev/null || true
# The Pi starts from a USB disk: QEMU's SD card reads only 3 MB/s, too slow to
# start in time. Without its FAT partition, so it can't be taken for a camera card.
sed -i '\#/boot/firmware#d' "$T/os/etc/fstab"
ROOT_ID=$(blkid -s PARTUUID -o value "${LOOP}p2")
umount -R "$T/os"
sfdisk -q --delete "$LOOP" 1
losetup -d "$LOOP"
sync
make_card a vfat
make_card b exfat

step "Starting the Pi"
qemu-system-aarch64 -machine raspi3b -display none -serial "file:$T/serial.log" \
  -monitor "unix:$T/monitor,server,nowait" \
  -kernel "$T/kernel8.img" -dtb "$T/pi3.dtb" \
  -append "console=ttyAMA1,115200 root=PARTUUID=$ROOT_ID rootfstype=ext4 rootwait rw net.ifnames=0 systemd.show_status=false" \
  -drive "if=none,id=system,format=raw,cache=unsafe,file=$IMG" -device usb-storage,drive=system \
  -netdev user,id=net0,hostfwd=tcp:127.0.0.1:2222-:22 -device usb-net,netdev=net0 &
QEMU=$!
wait_boot none
# shellcheck disable=SC2016
pi 'tr -d "\0" < /proc/device-tree/model; echo; . /etc/os-release; echo "$PRETTY_NAME, kernel $(uname -r)"; free -h | sed -n 2p
  echo "networkd-wait-online: $(systemctl is-enabled systemd-networkd-wait-online)"'
check "it's a Raspberry Pi 3 Model B" pi grep -q "'Raspberry Pi 3 Model B'" /proc/device-tree/model

step "Installing"
pi "date -s @$(date +%s) >/dev/null; /root/repo/install.sh"
check "status light service: running" pi systemctl is-active -q sd-uploader-status
check "light: off" light_is "red=off green=off blue=off"
check "a fresh install doesn't delete" pi grep -qx DELETE=dry-run /etc/sd-uploader/sd-uploader.conf
pi 'mkdir /srv/dropbox; printf "[dropbox]\ntype = alias\nremote = /srv/dropbox\n" > /var/lib/sd-uploader/rclone.conf'
check "sd-uploader status: connected" pi "sd-uploader status | grep -q 'Dropbox *connected'"

step "FAT32 card, DELETE=dry-run"
before=$(with_card a list_card)
insert a
t=$SECONDS
# The first card after a boot waits for network-online.target, and on this image
# systemd-networkd-wait-online holds that up for 2 minutes (NetworkManager runs the network).
check "starts by itself" wait_state uploading 180
echo "    after $((SECONDS - t)) s"
check "light: blue, blinking" light_is "red=off green=off blue=blink"
check "finishes" wait_state "done" 300
check "light: green" light_is "red=off green=on blue=off"
check "all files verified" log_has "PASS: all 4 files"
check "sorted by date" pi test -f /srv/dropbox/2026/07/IMG_0001.JPG -a -f /srv/dropbox/2026/08/MVI_0004.MOV
pull
check "card out: light off" wait_state idle 60
check "card out: LEDs off" light_is "red=off green=off blue=off"
check "card unchanged" [ "$(with_card a list_card)" = "$before" ]

step "exFAT card, DELETE=on, pulled out too early"
pi "sed -i 's/^DELETE=.*/DELETE=on/' /etc/sd-uploader/sd-uploader.conf"
before=$(with_card b list_card)
insert b
check "starts by itself" wait_state uploading 60
pull
check "goes red" wait_state error 60
check "light: red, blinking" light_is "red=blink green=off blue=off"
check "the upload has stopped" pi "! systemctl is-active -q 'sd-uploader@*'"
check "card unchanged" [ "$(with_card b list_card)" = "$before" ]

step "The same card again"
insert b
check "finishes" wait_state "done" 300
check "all files verified" log_has "PASS: all 4 files"
check "files deleted" log_has "deleted 4 files"
pull
check "card out: light off" wait_state idle 60
check "photos gone from the card" [ "$(with_card b photos_left)" = 0 ]
check "other files kept" with_card b test -f "$T/card/NOTES.TXT"

step "Updating, then restarting with a card already in"
pi /root/repo/install.sh
check "update keeps the settings" pi grep -qx DELETE=on /etc/sd-uploader/sd-uploader.conf
boot=$(pi cat /proc/sys/kernel/random/boot_id)
pi 'systemctl reboot' || true
while pi true 2>/dev/null; do sleep 1; done
insert a   # the FAT32 card still has its photos, already in Dropbox
wait_boot "$boot"
check "starts by itself and finishes" wait_state "done" 300
check "light: green" light_is "red=off green=on blue=off"
check "all files verified" log_has "PASS: all 4 files"
pull
check "photos gone from the card" [ "$(with_card a photos_left)" = 0 ]

step "Uninstalling"
pi /root/repo/uninstall.sh --purge
check "nothing left behind" pi '! find /etc /usr/local /var/lib /var/log /run -xdev -name "*sd-uploader*" | grep .'
check "Dropbox untouched" pi test -f /srv/dropbox/2026/07/IMG_0001.JPG

echo
if [ "$FAILS" -eq 0 ]; then printf '\033[32mAll tests passed\033[0m in %s s.\n' "$SECONDS"
else printf '\033[31m%s test(s) failed.\033[0m\n' "$FAILS"; exit 1; fi
