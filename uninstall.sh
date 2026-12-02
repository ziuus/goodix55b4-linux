#!/usr/bin/env bash
#
# Undo install.sh: remove fingerprint authentication from PAM and restore the
# distribution's libfprint package. Fingerprints stored by fprintd are kept
# unless --purge-prints is given.
#
# Run as root: sudo ./uninstall.sh
#
set -euo pipefail

PAM_LINE='auth       sufficient                  pam_fprintd.so max-tries=2 timeout=15'
KEEP_DRIVER=0
PURGE_PRINTS=0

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
Usage: sudo ./uninstall.sh [options]

  --keep-driver    Only remove the PAM line; leave the patched libfprint.
  --purge-prints   Also delete enrolled fingerprints for the invoking user.
  -h, --help       Show this help.
EOF
}

while (($#)); do
  case "$1" in
    --keep-driver)  KEEP_DRIVER=1; shift ;;
    --purge-prints) PURGE_PRINTS=1; shift ;;
    -h|--help)      usage; exit 0 ;;
    *) die "unknown option: $1" ;;
  esac
done

if [[ ${EUID} -ne 0 ]]; then
  command -v sudo >/dev/null || die "run this script as root"
  exec sudo -E bash "$0" "$@"
fi

TARGET_USER="${SUDO_USER:-}"
[[ -n $TARGET_USER && $TARGET_USER != root ]] || TARGET_USER=$(logname 2>/dev/null || true)

# ---------------------------------------------------------------- PAM undo

pam_file() {
  if [[ -f /etc/pam.d/system-auth ]]; then
    echo /etc/pam.d/system-auth
  elif [[ -f /etc/pam.d/common-auth ]]; then
    echo /etc/pam.d/common-auth
  fi
}

f=$(pam_file)
if [[ -n $f ]] && grep -q 'pam_fprintd\.so' "$f"; then
  backup="$f.bak.$(date +%Y%m%d%H%M%S)"
  cp -a "$f" "$backup"
  tmp=$(mktemp)
  grep -vxF "$PAM_LINE" "$f" > "$tmp" || true
  install -m 644 -o root -g root "$tmp" "$f"
  rm -f "$tmp"
  log "PAM: removed the fingerprint line from $f (backup: $backup)"
else
  log "PAM: no fingerprint line found; nothing to do"
fi

# ------------------------------------------------------------ driver undo

if [[ $KEEP_DRIVER -eq 1 ]]; then
  log "keeping the patched libfprint (--keep-driver)"
else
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

  log "restoring the distribution's libfprint"
  case "$FAMILY" in
    arch)
      pacman -S --noconfirm libfprint
      ;;
    debian)
      export DEBIAN_FRONTEND=noninteractive
      apt-get install -y --reinstall libfprint-2-2
      ;;
    fedora)
      dnf install -y --allowerasing libfprint
      ;;
    suse)
      warn "on openSUSE reinstall the libfprint2 package manually:"
      warn "  sudo zypper install -f libfprint-2"
      ;;
    *)
      warn "unknown distribution; reinstall libfprint from your package manager"
      ;;
  esac
fi

if [[ $PURGE_PRINTS -eq 1 && -n $TARGET_USER ]]; then
  log "deleting enrolled fingerprints for $TARGET_USER"
  runuser -u "$TARGET_USER" -- fprintd-delete "$TARGET_USER" 2>/dev/null || true
fi

systemctl restart fprintd 2>/dev/null || true

printf '\n%sUninstalled.%s Reboot is not required; new logins use the password.\n' "$B" "$N"
