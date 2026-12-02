#!/usr/bin/env bash
#
# Universal installer for the Goodix 27c6:55b4 / 27c6:5584 fingerprint sensor
# on Linux. Installs a libfprint build with the goodix55b4 driver, enrolls a
# finger and (optionally) enables fingerprint authentication in PAM.
#
# The driver itself is TheWeirdDev/libfprint-goodix55b4-milan (LGPL-2.1+).
# This script only automates installing it on your distribution.
#
# Supported: Arch and derivatives, Debian 12/13, Ubuntu 24.04/26.04,
# Fedora 43/44/45, openSUSE (source build). Other distros can build from source.
#
# Usage: sudo ./install.sh [options]
#
set -euo pipefail

UPSTREAM_REPO="TheWeirdDev/libfprint-goodix55b4-milan"
FALLBACK_TAG="v1.94.100.m9"
LIBFPRINT_COMMIT="80a4b5ec612892c5c056c48dddaa561452cf37ec"
PAM_LINE='auth       sufficient                  pam_fprintd.so max-tries=2 timeout=15'

FINGER="right-index-finger"
DO_DRIVER=1
DO_ENROLL=1
DO_PAM=1
ASSUME_YES=0
DRY_RUN=0
FORCE_BUILD=0
TARGET_USER=""
WORKDIR=""

if [[ -t 1 ]]; then
  R=$'\e[31m' G=$'\e[32m' Y=$'\e[33m' B=$'\e[1m' N=$'\e[0m'
else
  R='' G='' Y='' B='' N=''
fi

log()  { printf '%s==>%s %s\n' "$G" "$N" "$*"; }
warn() { printf '%s warning:%s %s\n' "$Y" "$N" "$*" >&2; }
die()  { printf '%s error:%s %s\n' "$R" "$N" "$*" >&2; exit 1; }

usage() {
  cat <<'EOF'
Usage: sudo ./install.sh [options]

Options:
  --finger NAME     Finger to enroll (default: right-index-finger).
                    Other examples: left-index-finger, right-thumb.
  --skip-driver     Do not install/replace libfprint (e.g. re-run after provisioning).
  --no-enroll       Do not run fprintd-enroll.
  --no-pam          Do not add fingerprint authentication to PAM.
  --build           Always build the driver from source, ignoring prebuilt packages.
  --dry-run         Detect the system and print the plan, change nothing.
  -y, --yes         Do not ask for confirmation.
  -h, --help        Show this help.

The driver: https://github.com/TheWeirdDev/libfprint-goodix55b4-milan
EOF
}

while (($#)); do
  case "$1" in
    --finger)      [[ $# -ge 2 ]] || die "--finger needs a value"; FINGER=$2; shift 2 ;;
    --skip-driver) DO_DRIVER=0; shift ;;
    --no-enroll)   DO_ENROLL=0; shift ;;
    --no-pam)      DO_PAM=0; shift ;;
    --build)       FORCE_BUILD=1; shift ;;
    --dry-run)     DRY_RUN=1; shift ;;
    -y|--yes)      ASSUME_YES=1; shift ;;
    -h|--help)     usage; exit 0 ;;
    *)             die "unknown option: $1 (see --help)" ;;
  esac
done

# Everything except a dry run needs root.
if [[ $DRY_RUN -eq 0 && ${EUID} -ne 0 ]]; then
  command -v sudo >/dev/null || die "run this script as root"
  exec sudo -E bash "$0" "$@"
fi

if [[ $DRY_RUN -eq 0 ]]; then
  TARGET_USER="${SUDO_USER:-}"
  if [[ -z $TARGET_USER || $TARGET_USER == root ]]; then
    TARGET_USER=$(logname 2>/dev/null || true)
  fi
  [[ -n $TARGET_USER ]] || die "cannot determine your user; run with: sudo -u \$USER ... or set SUDO_USER"
  [[ $TARGET_USER != root ]] || die "refusing to enroll a fingerprint for root"
fi

# ---------------------------------------------------------------- detection

sensor_present() {
  local f p
  for f in /sys/bus/usb/devices/*/idVendor; do
    [[ -r $f ]] || continue
    [[ $(<"$f") == "27c6" ]] || continue
    p=$(<"${f%idVendor}idProduct")
    case "$p" in
      55b4|5584) return 0 ;;
    esac
  done
  return 1
}

# shellcheck disable=SC1091
[[ -r /etc/os-release ]] && . /etc/os-release
DISTRO_ID=${ID:-unknown}
DISTRO_VER=${VERSION_ID:-}
FAMILY=unknown

case "$DISTRO_ID" in
  arch|archarm|endeavouros|manjaro|garuda|cachyos|artix) FAMILY=arch ;;
  debian|ubuntu|linuxmint|pop|elementary|zorin|kali|neon|raspbian) FAMILY=debian ;;
  fedora|nobara) FAMILY=fedora ;;
  opensuse*|suse|sles) FAMILY=suse ;;
esac
if [[ $FAMILY == unknown ]]; then
  case " ${ID_LIKE:-} " in
    *debian*|*ubuntu*) FAMILY=debian ;;
    *arch*)            FAMILY=arch ;;
    *fedora*|*rhel*)   FAMILY=fedora ;;
    *suse*)            FAMILY=suse ;;
  esac
fi

sensor_present || die "Goodix 27c6:55b4 / 27c6:5584 not found on the USB bus.
       Is the fingerprint reader enabled in the BIOS? Check 'lsusb'."

log "sensor: Goodix 27c6:55b4/5584 detected"
log "distro: ${PRETTY_NAME:-$DISTRO_ID $DISTRO_VER} (family: $FAMILY)"

if [[ $DRY_RUN -eq 0 && $FAMILY == unknown ]]; then
  die "unsupported distribution family. Build from source manually:
       https://github.com/$UPSTREAM_REPO#build-it-yourself"
fi

# ------------------------------------------------------------ release asset

latest_tag() {
  local tag=""
  if command -v curl >/dev/null; then
    tag=$(curl -fsSL --max-time 15 \
      "https://api.github.com/repos/$UPSTREAM_REPO/releases/latest" 2>/dev/null \
      | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n1) || true
  fi
  printf '%s\n' "${tag:-$FALLBACK_TAG}"
}

TAG=$(latest_tag)
VER=${TAG#v}
ASSET=""
ARCH=$(uname -m)

if [[ $FORCE_BUILD -eq 0 ]]; then
  case "$FAMILY" in
    arch)
      [[ $ARCH == x86_64 ]] && ASSET="libfprint-goodix55b4-${VER}-1-x86_64.pkg.tar.zst"
      ;;
    debian)
      case "$DISTRO_ID:$DISTRO_VER" in
        debian:12)  ASSET="libfprint-goodix55b4_${VER}-1_debian12_amd64.deb" ;;
        debian:13)  ASSET="libfprint-goodix55b4_${VER}-1_debian13_amd64.deb" ;;
        ubuntu:24.04) ASSET="libfprint-goodix55b4_${VER}-1_ubuntu24.04_amd64.deb" ;;
        ubuntu:26.04) ASSET="libfprint-goodix55b4_${VER}-1_ubuntu26.04_amd64.deb" ;;
      esac
      ;;
    fedora)
      case "$DISTRO_VER" in
        43|44|45) ASSET="libfprint-goodix55b4-${VER}-1.fc${DISTRO_VER}.x86_64.rpm" ;;
      esac
      ;;
  esac
fi

if [[ -n $ASSET && $ARCH != x86_64 ]]; then
  ASSET=""
fi

if [[ -n $ASSET ]]; then
  log "driver: prebuilt $ASSET ($TAG)"
else
  log "driver: no matching prebuilt package, will build from source ($TAG)"
fi

if [[ $DRY_RUN -eq 1 ]]; then
  log "plan:"
  printf '       install driver : %s\n' "${ASSET:-build from source}"
  printf '       enroll finger  : %s\n' "$FINGER"
  printf '       PAM fingerprint: %s\n' "$([[ $DO_PAM -eq 1 ]] && echo yes || echo no)"
  printf '       driver step    : %s\n' "$([[ $DO_DRIVER -eq 1 ]] && echo yes || echo skipped)"
  exit 0
fi

command -v curl >/dev/null || die "curl is required to download the driver"

if [[ $ASSUME_YES -eq 0 && -t 0 ]]; then
  echo
  printf 'This replaces the distribution libfprint with a patched build and adds\n'
  printf 'fingerprint authentication to PAM. Continue? [Y/n] '
  read -r answer
  case "$answer" in
    [nN]*) die "aborted" ;;
  esac
fi

WORKDIR=$(mktemp -d /var/tmp/goodix55b4.XXXXXX)
cleanup() { rm -rf "$WORKDIR"; }
trap cleanup EXIT

# --------------------------------------------------------------- helpers

pm_install_fprintd() {
  command -v fprintd-enroll >/dev/null && return 0
  log "installing fprintd"
  case "$FAMILY" in
    arch)   pacman -S --needed --noconfirm fprintd ;;
    debian) DEBIAN_FRONTEND=noninteractive apt-get update -qq
            DEBIAN_FRONTEND=noninteractive apt-get install -y fprintd ;;
    fedora) dnf install -y fprintd ;;
    suse)   zypper --non-interactive install fprintd ;;
  esac
}

install_build_deps() {
  log "installing build dependencies"
  case "$FAMILY" in
    arch)
      pacman -S --needed --noconfirm git meson ninja python patchelf \
        glib2 glib2-devel libgusb libgudev openssl pixman libdeflate systemd \
        systemd-libs gobject-introspection python-cairo python-gobject \
        cairo
      ;;
    debian)
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -qq
      apt-get install -y git meson ninja-build python3 pkg-config \
        libglib2.0-dev libgusb-dev libgudev-1.0-dev libssl-dev \
        libpixman-1-dev libdeflate-dev libsystemd-dev libcairo2-dev \
        libgirepository1.0-dev python3-cairo python3-gi gobject-introspection
      ;;
    fedora)
      dnf install -y git meson ninja-build python3 pkgconf-pkg-config \
        glib2-devel libgusb-devel libgudev-devel openssl-devel \
        pixman-devel libdeflate-devel systemd-devel cairo-devel \
        gobject-introspection-devel python3-cairo python3-gobject
      ;;
    suse)
      zypper --non-interactive install git meson ninja python3 pkg-config \
        glib2-devel libgusb-devel libgudev-1_0-devel libopenssl-devel \
        libpixman-1-0-devel libdeflate-devel systemd-devel cairo-devel \
        gobject-introspection-devel python3-cairo python3-gobject
      ;;
  esac
}

download_prebuilt() {
  local base="https://github.com/$UPSTREAM_REPO/releases/download/$TAG"
  log "downloading $ASSET"
  curl -fL --retry 3 --connect-timeout 15 -o "$WORKDIR/$ASSET" "$base/$ASSET"
  curl -fL --retry 3 --connect-timeout 15 -o "$WORKDIR/SHA256SUMS" "$base/SHA256SUMS"
  (
    cd "$WORKDIR"
    grep -F "./$ASSET" SHA256SUMS > sums.one \
      || die "asset $ASSET not listed in SHA256SUMS"
    sha256sum -c sums.one
  )
}

install_prebuilt() {
  log "installing $ASSET (replaces the distribution's libfprint)"
  case "$FAMILY" in
    arch)
      pacman -U --noconfirm "$WORKDIR/$ASSET"
      ;;
    debian)
      export DEBIAN_FRONTEND=noninteractive
      apt-get install -y "$WORKDIR/$ASSET"
      ;;
    fedora)
      dnf install -y --allowerasing "$WORKDIR/$ASSET"
      ;;
  esac
}

build_from_source() {
  install_build_deps
  log "cloning libfprint (pinned commit)"
  git clone --filter=blob:none https://gitlab.freedesktop.org/libfprint/libfprint.git \
    "$WORKDIR/libfprint"
  git -C "$WORKDIR/libfprint" checkout "$LIBFPRINT_COMMIT"

  log "cloning driver $TAG"
  git clone --depth 1 --branch "$TAG" "https://github.com/$UPSTREAM_REPO.git" \
    "$WORKDIR/driver"

  log "integrating the goodix55b4 driver"
  python3 "$WORKDIR/driver/scripts/integrate.py" "$WORKDIR/libfprint"

  log "building (this takes a few minutes)"
  meson setup "$WORKDIR/build" "$WORKDIR/libfprint" \
    --prefix=/usr \
    -Ddrivers=all \
    -Dudev_rules_dir=/usr/lib/udev/rules.d \
    -Ddoc=false \
    -Dinstalled-tests=false \
    -Dgtk-examples=false
  meson compile -C "$WORKDIR/build"

  log "installing libfprint"
  meson install -C "$WORKDIR/build"
}

# --------------------------------------------------------------- PAM setup

pam_file() {
  if [[ -f /etc/pam.d/system-auth ]]; then
    echo /etc/pam.d/system-auth
  elif [[ -f /etc/pam.d/common-auth ]]; then
    echo /etc/pam.d/common-auth
  fi
}

setup_pam() {
  local f backup tmp
  f=$(pam_file)
  [[ -n $f ]] || { warn "no PAM auth file found; skipping PAM setup"; return 0; }

  if grep -q 'pam_fprintd\.so' "$f"; then
    log "PAM: pam_fprintd already configured in $f"
    return 0
  fi

  backup="$f.bak.$(date +%Y%m%d%H%M%S)"
  cp -a "$f" "$backup"
  tmp=$(mktemp)
  if grep -qE '^auth[[:space:]]+required[[:space:]]+pam_faillock\.so[[:space:]]+preauth' "$f"; then
    awk -v line="$PAM_LINE" '
      { print }
      /^auth[[:space:]]+required[[:space:]]+pam_faillock\.so[[:space:]]+preauth/ {
        if (!done) { print line; done = 1 }
      }
    ' "$f" > "$tmp"
  elif grep -q 'pam_unix\.so' "$f"; then
    awk -v line="$PAM_LINE" '
      !done && /pam_unix\.so/ { print line; done = 1 }
      { print }
    ' "$f" > "$tmp"
  else
    rm -f "$tmp"
    warn "could not find an insertion point in $f; skipping PAM setup"
    return 0
  fi

  install -m 644 -o root -g root "$tmp" "$f"
  rm -f "$tmp"
  log "PAM: fingerprint enabled in $f (backup: $backup)"
}

# ---------------------------------------------------------------- run steps

if [[ $DO_DRIVER -eq 1 ]]; then
  if [[ -n $ASSET ]]; then
    download_prebuilt
    install_prebuilt
  else
    build_from_source
  fi
  pm_install_fprintd
else
  log "skipping driver install (--skip-driver)"
fi

log "restarting fprintd"
systemctl restart fprintd 2>/dev/null || systemctl start fprintd 2>/dev/null || true
sleep 1
systemctl is-active --quiet fprintd || warn "fprintd is not running"

if [[ $DO_PAM -eq 1 ]]; then
  setup_pam
fi

NEED_PROVISION=0
if [[ $DO_ENROLL -eq 1 ]]; then
  if [[ ! -t 0 ]]; then
    warn "no TTY: enroll manually with: fprintd-enroll -f $FINGER"
  else
    log "enrolling $FINGER — touch the sensor repeatedly when asked"
    set +e
    if command -v runuser >/dev/null; then
      runuser -u "$TARGET_USER" -- fprintd-enroll -f "$FINGER" 2>&1 | tee "$WORKDIR/enroll.log"
    else
      sudo -u "$TARGET_USER" fprintd-enroll -f "$FINGER" 2>&1 | tee "$WORKDIR/enroll.log"
    fi
    rc=${PIPESTATUS[0]}
    set -e
    if [[ $rc -ne 0 ]] && grep -qiE 'zero PSK|not provisioned' "$WORKDIR/enroll.log"; then
      NEED_PROVISION=1
    elif [[ $rc -ne 0 ]]; then
      warn "enrollment did not complete; retry with: fprintd-enroll -f $FINGER"
    fi
  fi
fi

echo
if [[ $NEED_PROVISION -eq 1 ]]; then
  printf '%sThis sensor needs one-time provisioning before it can be used.%s\n' "$Y" "$N"
  printf 'The sensor still holds a Windows pairing key / older firmware.\n\n'
  printf 'Run:\n  sudo ./provision.sh\n  sudo ./install.sh --skip-driver --finger %s\n\n' "$FINGER"
  printf 'Read the warning in provision.sh first: it flashes the sensor firmware.\n'
  exit 2
fi

printf '%sDone.%s\n' "$B" "$N"
printf '  verify : fprintd-verify -f %s\n' "$FINGER"
printf '  list   : fprintd-list %s\n' "$TARGET_USER"
if [[ $DO_PAM -eq 1 ]]; then
  printf '  test   : sudo -k && sudo true    (touch sensor, password fallback after 15s)\n'
  printf '  undo   : sudo ./uninstall.sh --keep-driver\n'
fi
