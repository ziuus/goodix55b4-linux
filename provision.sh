#!/usr/bin/env bash
#
# One-time provisioning for the Goodix 27c6:55b4 sensor, using
# mpi3d/goodix-fp-dump. This rewrites the sensor's pairing key to the
# all-zero PSK and flashes firmware GF3268_RTSEC_APP_10041 if needed.
#
# WARNING: this talks to the sensor's firmware update mode and flashes it.
# It normally works, but a failed flash can leave the sensor unusable until
# it is reflashed. Do not unplug the laptop or suspend during the process.
# Read https://github.com/mpi3d/goodix-fp-dump before running.
#
# Run as root: sudo ./provision.sh
#
set -euo pipefail

ASSUME_YES=0
DUMP_DIR=""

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
Usage: sudo ./provision.sh [-y|--yes]

  -y, --yes   Skip the interactive confirmation (for automation).
  -h, --help  Show this help.
EOF
}

while (($#)); do
  case "$1" in
    -y|--yes) ASSUME_YES=1; shift ;;
    -h|--help) usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

if [[ ${EUID} -ne 0 ]]; then
  command -v sudo >/dev/null || die "run this script as root"
  exec sudo -E bash "$0" "$@"
fi

sensor_present() {
  local f p
  for f in /sys/bus/usb/devices/*/idVendor; do
    [[ -r $f ]] || continue
    [[ $(<"$f") == "27c6" ]] || continue
    p=$(<"${f%idVendor}idProduct")
    case "$p" in 55b4|5584) return 0 ;; esac
  done
  return 1
}

sensor_present || die "Goodix 27c6:55b4/5584 not found. Nothing to provision."

# shellcheck disable=SC1091
[[ -r /etc/os-release ]] && . /etc/os-release
DISTRO_ID=${ID:-unknown}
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
[[ $FAMILY != unknown ]] || die "unsupported distribution; see https://github.com/mpi3d/goodix-fp-dump"

cat <<'BANNER'

  This will:
    1. put the fingerprint sensor into firmware update mode
    2. flash GF3268_RTSEC_APP_10041 (keeps an existing valid firmware)
    3. replace the Windows pairing key with the zero PSK
    4. run a quick TLS self-test

  The sensor is USB 27c6:55b4. Do not suspend or unplug the machine while
  this runs. A failed flash can brick the sensor until it is reflashed.

BANNER

if [[ $ASSUME_YES -eq 0 ]]; then
  [[ -t 0 ]] || die "no TTY for confirmation; re-run with --yes if you accept the risk"
  read -r -p "Type FLASH to continue: " answer
  [[ $answer == FLASH ]] || { echo "aborted"; exit 1; }
fi

log "installing prerequisites"
case "$FAMILY" in
  arch)
    pacman -S --needed --noconfirm python git openssl base-devel
    ;;
  debian)
    export DEBIAN_FRONTEND=noninteractive
    apt-get update -qq
    apt-get install -y python3 python3-venv python3-dev build-essential \
      libffi-dev libssl-dev git openssl
    ;;
  fedora)
    dnf install -y python3 python3-devel python3-pip gcc make git openssl-devel
    ;;
  suse)
    zypper --non-interactive install python3 python3-devel python3-pip \
      gcc make git libopenssl-devel
    ;;
esac

WORKDIR=$(mktemp -d /var/tmp/goodix55b4-provision.XXXXXX)
cleanup() {
  rm -rf "$WORKDIR"
  systemctl start fprintd 2>/dev/null || true
}
trap cleanup EXIT

log "creating a Python virtualenv"
python3 -m venv "$WORKDIR/venv"
"$WORKDIR/venv/bin/pip" install --quiet --upgrade pip
"$WORKDIR/venv/bin/pip" install --quiet \
  pyusb crcmod python-periphery spidev pycryptodome crccheck cryptography

log "fetching goodix-fp-dump (firmware + flash tool)"
git clone --quiet --depth 1 --recurse-submodules --shallow-submodules \
  https://github.com/mpi3d/goodix-fp-dump.git "$WORKDIR/goodix-fp-dump"
DUMP_DIR="$WORKDIR/goodix-fp-dump"

# The flashing tool claims the USB device, so fprintd must not hold it.
systemctl stop fprintd 2>/dev/null || true

log "flashing / provisioning — touch the sensor when the tool asks"
echo
set +e
(
  cd "$DUMP_DIR"
  "$WORKDIR/venv/bin/python" run_55b4.py
)
rc=$?
set -e
echo

if [[ $rc -ne 0 ]]; then
  warn "the provisioning tool exited with status $rc"
  warn "check the output above; if firmware was not written, the sensor"
  warn "is unchanged and you can retry. Do not retry a partially flashed sensor."
  exit $rc
fi

log "restarting fprintd"
systemctl restart fprintd 2>/dev/null || systemctl start fprintd 2>/dev/null || true

printf '\n%sProvisioning finished.%s\n' "$B" "$N"
printf 'Next: enroll a finger:\n  fprintd-enroll -f right-index-finger\n'
printf 'Then install PAM integration if you have not already:\n  sudo ./install.sh --skip-driver\n'
