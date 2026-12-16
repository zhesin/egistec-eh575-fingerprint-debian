#!/bin/bash
# SPDX-License-Identifier: LGPL-2.1-or-later
# Build, test and package the EgisTec EH575 (1c7a:0575) driver for Debian 13.
# Builds and tests run in bubblewrap: no network, no access to your home.
set -eu
cd "$(dirname "$(readlink -f "$0")")"
W=$PWD; B=$W/build
DEB=$W/eh575-driver.deb
PKG=libfprint-eh575-experimental
[ "$(id -u)" != 0 ] || { echo "Run without sudo; the script asks for it when needed."; exit 1; }
umask 022

die() { echo "$*" >&2; exit 1; }

EXTRA=()
box() {
  [ -d "$B/root/usr" ] || die "Run first: ./eh575.sh deps"
  mkdir -p "$B/out" "$B/state"; chmod 700 "$B/state"
  bwrap --ro-bind / / --overlay-src /usr --overlay-src "$B/root/usr" --tmp-overlay /usr \
    --dev /dev --proc /proc --tmpfs /tmp --tmpfs /home --tmpfs /run --ro-bind-try /run/udev /run/udev \
    --ro-bind "$W/driver" /tmp/src --bind "$B/out" /tmp/out --bind "$B/state" /tmp/state \
    --unshare-net --unshare-pid --die-with-parent --clearenv --chdir /tmp \
    --setenv PATH /usr/bin --setenv HOME /tmp --setenv LANG C.UTF-8 --setenv CC gcc --setenv CXX g++ \
    "${EXTRA[@]}" "$@"
}

# The USB node number changes after suspend or reboot.
node() {
  local d
  for d in /sys/bus/usb/devices/*; do
    if [ "$(cat "$d/idVendor" 2>/dev/null)" = 1c7a ] && [ "$(cat "$d/idProduct" 2>/dev/null)" = 0575 ]; then
      printf '/dev/bus/usb/%03d/%03d\n' "$(cat "$d/busnum")" "$(cat "$d/devnum")"; return
    fi
  done
  echo "Reader 1c7a:0575 not found." >&2; return 1
}

cmd_check() {
  local d rev ok=1
  . /etc/os-release
  if [ "$ID" = debian ] && [ "${VERSION_ID:-}" = 13 ]; then echo "[ok] $PRETTY_NAME"
  else echo "[!!] Only tested on Debian 13, this is ${PRETTY_NAME:-?}"; ok=0; fi
  if [ "$(dpkg --print-architecture)" = amd64 ]; then echo "[ok] amd64"; else echo "[!!] amd64 required"; ok=0; fi
  if command -v bwrap >/dev/null && bwrap --help 2>&1 | grep -q -- --tmp-overlay; then echo "[ok] $(bwrap --version)"
  else echo "[!!] bubblewrap 0.11+ required: sudo apt install bubblewrap"; ok=0; fi
  rev=
  for d in /sys/bus/usb/devices/*; do
    [ "$(cat "$d/idVendor" 2>/dev/null):$(cat "$d/idProduct" 2>/dev/null)" != 1c7a:0575 ] || rev=$(cat "$d/bcdDevice")
  done
  case "$rev" in
    1072) echo "[ok] EH575 revision 1072" ;;
    "") echo "[!!] Reader 1c7a:0575 not found"; ok=0 ;;
    *) echo "[!!] Revision $rev: the driver only accepts 1072"; ok=0 ;;
  esac
  [ $ok = 1 ]
}

cmd_deps() {
  local list
  rm -rf "$B/debs" "$B/root"; mkdir -p "$B/debs" "$B/root/usr"
  list=$(LC_ALL=C apt-get -s install --no-install-recommends meson ninja-build gcc g++ pkgconf \
    libglib2.0-dev libgusb-dev libopencv-core-dev libopencv-imgproc-dev libopencv-features2d-dev \
    libopencv-calib3d-dev libopencv-video-dev) || die "apt could not resolve packages. Try: sudo apt update"
  list=$(awk '/^Inst/{print $2}' <<<"$list")
  # Only opencv4.pc is needed from this one, so skip its dependencies.
  dpkg -s libopencv-dev >/dev/null 2>&1 || list="$list libopencv-dev"
  (cd "$B/debs" && xargs -r apt-get download <<<"$list")
  for d in "$B"/debs/*.deb; do [ ! -e "$d" ] || dpkg-deb -x "$d" "$B/root"; done
  rm -rf "$B/debs"
  echo "Toolchain unpacked to build/root; nothing installed system-wide."
}

cmd_build() {
  [ -f "$B/out/b/build.ninja" ] || box meson setup /tmp/out/b /tmp/src \
    -Ddrivers=egis0575 -Degis0575_ridge=true -Dintrospection=false -Ddoc=false \
    -Dinstalled-tests=false -Dudev_rules=disabled -Dudev_hwdb=disabled
  box meson compile -C /tmp/out/b
}

cmd_deb() {
  local R L V url commit tree count
  [ -f "$B/out/b/libfprint/libfprint-2.so.2.0.0" ] || die "Run first: ./eh575.sh build"
  . "$W/UPSTREAM"
  V="0.2+git.$count.${commit:0:12}~deb13u1"
  R=$(mktemp -d); trap "rm -rf '$R'" EXIT; chmod 755 "$R"
  mkdir -p "$R"/{DEBIAN,opt/eh575-libfprint/lib,usr/lib/systemd/system/fprintd.service.d,usr/share/doc/$PKG,var/lib/eh575-libfprint}
  mkdir -m 700 "$R/var/lib/eh575-libfprint/calibration"
  box strip --strip-unneeded -o /tmp/out/libfprint-stripped.so /tmp/out/b/libfprint/libfprint-2.so.2.0.0
  L=$R/opt/eh575-libfprint/lib
  install -m 644 "$B/out/libfprint-stripped.so" "$L/libfprint-2.so.2.0.0"
  ln -s libfprint-2.so.2.0.0 "$L/libfprint-2.so.2"
  install -m 644 packaging/60-eh575-native.conf "$R/usr/lib/systemd/system/fprintd.service.d/"
  cat driver/COPYING driver/libfprint/drivers/egis0575-{prototype,reference}-MIT.txt > "$R/usr/share/doc/$PKG/copyright"
  sed "s|@VERSION@|$V|; s|@URL@|$url|; s|@COMMIT@|$commit|" packaging/control.in > "$R/DEBIAN/control"
  install -m 755 packaging/postinst packaging/postrm "$R/DEBIAN/"
  rm -f "$DEB"; dpkg-deb --root-owner-group --build "$R" "$DEB"
}

cmd_series() {
  # Only attempts that reach the matcher are counted.
  local who good n yes=0 no=0 bad=0 key out r
  case "${1:-}" in
    own) who="ENROLLED finger"; good="MATCH" ;;
    other) who="OTHER finger"; good="NO MATCH" ;;
    *) die "Usage: series own|other [N]" ;;
  esac
  n=${2:-10}
  [ -f "$B/state/native-print.bin" ] || die "No test enrollment. Run first: ./eh575.sh enroll"
  while [ $((yes + no)) -lt "$n" ]; do
    echo; echo "== Attempt $((yes + no + 1)) of $n: $who"
    read -r -p "Lift your finger and press Enter (q to stop): " key || break
    [ "$key" != q ] || break
    echo "Do not touch the reader until 'Reader calibrated'."
    out=$("$W/eh575.sh" verify 2>&1 | tee >(cat >&2)) || true
    case "$out" in
      *"Native result: NO MATCH"*) no=$((no + 1)) ;;
      *"Native result: MATCH"*) yes=$((yes + 1)) ;;
      *"No access"*|*"Open failed"*|*"No native"*|*"not found"*) break ;;
      *) bad=$((bad + 1)); echo "Not counted, retrying." ;;
    esac
  done
  r="$(date '+%F %T') | $who | MATCH: $yes | NO MATCH: $no | not counted: $bad | expected: $good"
  echo; echo "$r"; echo "$r" >> results.txt
}

cmd_status() {
  local f
  dpkg-query -W -f='[ok] ${Package} ${Version}\n' "$PKG" 2>/dev/null || echo "[!!] $PKG is not installed"
  if f=$(LC_ALL=C timeout 20 fprintd-list "$USER" 2>&1); then
    case "$f" in
      *EH575*) echo "[ok] fprintd sees the reader" ;;
      *) echo "[!!] fprintd does not see the reader" ;;
    esac
    case "$f" in
      *"#0:"*) echo "[ok] Enrolled for $USER: $(sed -n 's/^ - #[0-9]*: //p' <<<"$f" | tr '\n' ' ')" ;;
      *) echo "[!!] No finger enrolled for $USER (enrolling with sudo enrolls root)" ;;
    esac
  else echo "[!!] fprintd does not respond: $f"; fi
  f=$(grep -l '^[^#]*pam_fprintd' /etc/pam.d/* 2>/dev/null | tr '\n' ' ')
  case "$f" in
    "/etc/pam.d/gdm-fingerprint ") echo "[ok] Fingerprint is limited to GDM login/unlock; sudo is unaffected" ;;
    "") echo "[!!] /etc/pam.d/gdm-fingerprint is missing" ;;
    *) echo "[!!] Fingerprint is enabled beyond GDM: $f" ;;
  esac
  [ -z "${SSH_CONNECTION:-}" ] || echo "[!!] SSH session: run fprintd-enroll and fprintd-verify locally"
}

case "${1:-}" in
  check) cmd_check ;;
  deps) cmd_deps ;;
  build) cmd_build ;;
  selftest) box meson test -C /tmp/out/b --no-rebuild --print-errorlogs --suite egis0575 ;;
  deb) cmd_deb ;;
  allow) N=$(node); echo "Granting $USER temporary access to $N"; sudo setfacl -m "u:$USER:rw" "$N" ;;
  deny) N=$(node); sudo setfacl -b "$N"; echo "Access to $N revoked." ;;
  open|idle|capture|enroll|verify)
    N=$(node)
    [ -w "$N" ] || die "No access to $N. Run first: ./eh575.sh allow"
    [ -x "$B/out/b/tests/eh575-smoke" ] || die "Run first: ./eh575.sh build"
    EXTRA=(--dev-bind "$N" "$N" --chdir /tmp/state
           --setenv LD_LIBRARY_PATH /tmp/out/b/libfprint --setenv FP_DRIVERS_ALLOWLIST egis0575)
    box /tmp/out/b/tests/eh575-smoke "$1" ;;
  series) shift; cmd_series "$@" ;;
  clean) rm -f "$B/state/native-print.bin"; echo "Test enrollment deleted." ;;
  status) cmd_status ;;
  *) cat <<'T'
Build:         check | deps | build | selftest | deb
Isolated test: allow | open | capture | enroll | verify | series own|other [N] | clean | deny
Installed:     status
T
     exit 2 ;;
esac
