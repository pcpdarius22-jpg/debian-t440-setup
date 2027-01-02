#!/usr/bin/env bash
# setup-t440.sh - post-install setup for Debian 13 (trixie) amd64 on a ThinkPad T440.
#
# Run it AFTER a fresh Debian 13 install, as root, from your normal user account:
#   sudo ./setup-t440.sh            install everything
#   sudo ./setup-t440.sh --dry-run  show the plan, change nothing
#   sudo ./setup-t440.sh --check    verify the installed system, change nothing
#
# As root without sudo (SUDO_USER is empty), name the user to set up:
#   TARGET_USER=yourname ./setup-t440.sh
#
# SAFETY:
#   * This script NEVER partitions, formats, or wipes a disk.
#   * It does not touch boot entries or the bootloader itself. It only adds
#     kernel parameters to /etc/default/grub and runs update-grub.
#   * Every file it overwrites is backed up first in /var/backups/setup-t440/.
#   * It installs the realtime kernel next to the normal kernel. The normal
#     kernel stays installed as a fallback in the GRUB "Advanced options" menu.
#   * All output goes to the screen and to /var/log/setup-t440.log.

set -Eeuo pipefail

# On any unhandled failure, print the line number and the command.
trap 'printf "\nERROR: command failed (exit %s) at line %s: %s\n" "$?" "$LINENO" "$BASH_COMMAND" >&2' ERR

# Close our end of the log pipe and wait, so tee writes the last lines
# before the script exits.
flush_log() {
  exec 1>&- 2>&- || true
  wait 2>/dev/null || true
}
trap flush_log EXIT

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
FILES="$SCRIPT_DIR/files"
LOG="/var/log/setup-t440.log"
BACKUP_ROOT="/var/backups/setup-t440"
STAMP="$(date +%Y%m%d-%H%M%S)"
SRC_DIR="/usr/local/src/t440-setup"

# Pinned upstream versions (checked 2026-12-31). Do not change one without
# testing the whole setup again.
SXWM_REPO="https://github.com/uint23/sxwm.git"
SXWM_COMMIT="f121814d4aaf084f634a0fc1438a69649582a461"
SXBAR_REPO="https://github.com/uint23/sxbar.git"
SXBAR_COMMIT="2fe788d4953da799660b87c6b1b8698e226b6d95"
ST_REPO="https://git.suckless.org/st"
ST_COMMIT="fdaadd5b1e1bc900769b3c38031c0a658e5cd4da"
PLAN9_REPO="https://github.com/wintermute-cell/xcursor-plan9.git"
PLAN9_COMMIT="e0a605c16aff63f8eb958a8415441bf82de09245"
NEKO_URL="https://github.com/crgimenes/neko/releases/download/v0.1.46/neko-linux-amd64.gz"
NEKO_SHA256="23ec7e97a80f8d47ba485ef81b2518811496bcea073d465910a43e28b836fca7"

DRY_RUN=false
CHECK_ONLY=false
TARGET_USER="${TARGET_USER:-}"
TARGET_GROUP=""
TARGET_HOME=""
GPU_INTEL=false
ROOT_IS_SSD=false
HW_PKGS=()
CHECKS_FAILED=0

usage() {
  cat <<'EOF'
setup-t440.sh - thinkpad t440 setup for Debian 13 (trixie) amd64

Usage:
  sudo ./setup-t440.sh            install packages and configuration
  sudo ./setup-t440.sh --dry-run  show every step, change nothing
  sudo ./setup-t440.sh --check    check the installed system, change nothing
  TARGET_USER=name ./setup-t440.sh   run as root without sudo
  ./setup-t440.sh --help          show this text

This script never partitions or formats a disk. Read README.md first.
EOF
}

say()  { printf '\n==> %s\n' "$*"; }
info() { printf '    %s\n' "$*"; }
warn() { printf 'WARNING: %s\n' "$*" >&2; }
die()  { printf 'ERROR: %s\n' "$*" >&2; exit 1; }

run() {
  if $DRY_RUN; then
    printf '[dry-run] %s\n' "$*"
  else
    "$@"
  fi
}

# Like run, but a failure only warns and the script goes on.
try_run() {
  if ! run "$@"; then
    warn "Command failed: $*"
  fi
}

# ---------------------------------------------------------------------------
# Preflight
# ---------------------------------------------------------------------------

check_root_and_os() {
  [ "$(id -u)" -eq 0 ] || die "Run this script as root, from your normal user: sudo ./setup-t440.sh"

  mkdir -p "$(dirname "$LOG")"
  exec > >(tee -a "$LOG") 2>&1

  local target="${SUDO_USER:-}"
  if [ -z "$target" ] || [ "$target" = "root" ]; then
    if [ -n "$TARGET_USER" ]; then
      target="$TARGET_USER"
    else
      # No sudo: pick the normal user account (UID 1000..59999, real shell).
      # If there are several, prefer one in the sudo or adm group.
      local candidates=() admins=() u uid rest shell
      while IFS=: read -r u _ uid _ _ rest shell; do
        [ "$uid" -ge 1000 ] 2>/dev/null || continue
        [ "$uid" -lt 60000 ] || continue
        case "$shell" in ''|*/nologin|*/false) continue ;; esac
        candidates+=("$u")
      done < <(getent passwd)
      if [ "${#candidates[@]}" -ne 1 ]; then
        for u in "${candidates[@]}"; do
          case " $(id -nG "$u" 2>/dev/null) " in
            *" sudo "*|*" adm "*) admins+=("$u") ;;
          esac
        done
        if [ "${#admins[@]}" -ge 1 ]; then
          candidates=("${admins[@]}")
        fi
      fi
      if [ "${#candidates[@]}" -eq 1 ]; then
        target="${candidates[0]}"
      else
        die "No single normal user account found. Run as root with TARGET_USER=<name> ./setup-t440.sh, or install sudo and run: sudo ./setup-t440.sh"
      fi
    fi
  fi
  if [ -z "$target" ] || [ "$target" = "root" ]; then
    die "The target user must be a normal user account, not root: TARGET_USER=<name> ./setup-t440.sh"
  fi
  id "$target" >/dev/null 2>&1 || die "User not found: $target"
  TARGET_USER="$target"
  TARGET_GROUP="$(id -gn "$TARGET_USER")"
  TARGET_HOME="$(getent passwd "$TARGET_USER" | cut -d: -f6)"
  [ -n "$TARGET_HOME" ] && [ -d "$TARGET_HOME" ] || die "Home directory not found for $TARGET_USER"

  [ -r /etc/os-release ] || die "/etc/os-release not found"
  local os_id os_ver
  # shellcheck source=/dev/null
  os_id=$(. /etc/os-release; printf '%s' "${ID:-}")
  # shellcheck source=/dev/null
  os_ver=$(. /etc/os-release; printf '%s' "${VERSION_ID:-}")
  [ "$os_id" = "debian" ] || die "This script is for Debian 13 (found: ${os_id:-unknown})"
  [ "${os_ver%%.*}" = "13" ] || die "This script is for Debian 13 (found: ${os_ver:-unknown})"
  [ "$(dpkg --print-architecture)" = "amd64" ] || die "This script is for amd64 (found: $(dpkg --print-architecture))"
  [ -d /run/systemd/system ] || die "This script needs systemd (the Debian 13 default init)."

  # Check that the files that come with this script are present.
  local f
  for f in \
    config/sxwmrc config/sxbarc config/picom.conf config/neko-init.filo \
    config/Xresources config/audio.env st/config.h \
    system/92-t440.conf system/51-esi-u22xt-default.conf \
    system/52-esi-u22xt-no-suspend.conf system/95-audio-limits.conf \
    system/50-t440-tlp.conf system/99-t440-sysctl.conf system/zramswap \
    system/50-t440-wifi-powersave.conf system/greetd.toml system/sxwm.desktop \
    system/sxwm-session system/xclock-place system/t440-menu system/audio-safe \
    system/xinitrc system/t440-audio \
    system/20auto-upgrades system/50-t440-journald.conf system/smartd.conf \
    system/t440-grub-rt-default system/zzz-t440-rt-default \
    wallpapers/unix-thinkpad-cat.png; do
    [ -r "$FILES/$f" ] || die "Missing file: $FILES/$f"
  done

  info "Target user : $TARGET_USER ($TARGET_HOME)"
  info "System      : Debian $os_ver, amd64, kernel $(uname -r)"
  if $DRY_RUN; then
    info "Mode        : dry run, nothing will be changed"
  elif $CHECK_ONLY; then
    info "Mode        : check only, nothing will be changed"
  else
    info "Mode        : install"
  fi
}

# ---------------------------------------------------------------------------
# Backups
# ---------------------------------------------------------------------------

backup_file() {
  local src="$1"
  [ -e "$src" ] || return 0
  if $DRY_RUN; then
    info "[dry-run] would back up $src"
    return 0
  fi
  install -D -m 0644 "$src" "$BACKUP_ROOT/$STAMP/${src#/}"
}

# ---------------------------------------------------------------------------
# Hardware detection (read-only)
# ---------------------------------------------------------------------------

detect_hardware() {
  HW_PKGS=()
  GPU_INTEL=false
  ROOT_IS_SSD=false

  # CPU microcode
  local cpu_vendor
  cpu_vendor="$(awk -F': ' '/^vendor_id/{print $2; exit}' /proc/cpuinfo 2>/dev/null || true)"
  case "$cpu_vendor" in
    GenuineIntel) HW_PKGS+=(intel-microcode) ;;
    AuthenticAMD) HW_PKGS+=(amd64-microcode) ;;
    *) warn "Unknown CPU vendor '$cpu_vendor': no microcode package selected." ;;
  esac

  # GPU driver and video acceleration
  local dev class vendor
  for dev in /sys/bus/pci/devices/*; do
    [ -r "$dev/class" ] || continue
    class="$(cat "$dev/class")"
    case "$class" in
      0x03*)
        vendor="$(cat "$dev/vendor")"
        case "$vendor" in
          0x8086)
            GPU_INTEL=true
            HW_PKGS+=(xserver-xorg-video-intel i965-va-driver vainfo)
            info "GPU: Intel (8086) -> xserver-xorg-video-intel, i965-va-driver"
            ;;
          0x1002)
            HW_PKGS+=(xserver-xorg-video-amdgpu firmware-amd-graphics)
            info "GPU: AMD (1002) -> xserver-xorg-video-amdgpu, firmware-amd-graphics"
            ;;
          0x10de)
            HW_PKGS+=(xserver-xorg-video-nouveau firmware-misc-nonfree)
            warn "NVIDIA GPU found. The open nouveau driver is installed. For the proprietary driver, run 'nvidia-detect' by hand first."
            ;;
          *)
            HW_PKGS+=(firmware-misc-nonfree)
            warn "GPU vendor $vendor is unknown. The kernel modesetting driver is used."
            ;;
        esac
        ;;
    esac
  done

  # Wi-Fi firmware
  local wifi_seen=false
  for dev in /sys/bus/pci/devices/*; do
    [ -r "$dev/class" ] || continue
    class="$(cat "$dev/class")"
    case "$class" in
      0x028*)
        vendor="$(cat "$dev/vendor")"
        case "$vendor" in
          0x8086) HW_PKGS+=(firmware-iwlwifi); wifi_seen=true; info "Wi-Fi: Intel (8086) -> firmware-iwlwifi" ;;
          0x10ec) HW_PKGS+=(firmware-realtek); wifi_seen=true; info "Wi-Fi: Realtek (10ec) -> firmware-realtek" ;;
          0x168c) HW_PKGS+=(firmware-atheros); wifi_seen=true; info "Wi-Fi: Atheros/Qualcomm (168c) -> firmware-atheros" ;;
          0x14e4) HW_PKGS+=(firmware-brcm80211); wifi_seen=true; info "Wi-Fi: Broadcom (14e4) -> firmware-brcm80211" ;;
          0x14c3) HW_PKGS+=(firmware-mediatek); wifi_seen=true; info "Wi-Fi: MediaTek (14c3) -> firmware-mediatek" ;;
          *) warn "Unknown Wi-Fi vendor $vendor: no firmware package selected." ;;
        esac
        ;;
    esac
  done
  if ! $wifi_seen; then
    warn "No PCI Wi-Fi card detected. If your Wi-Fi is a USB device, install its firmware by hand."
  fi
  HW_PKGS+=(firmware-misc-nonfree)

  # Battery (laptop check)
  local has_battery=false
  for dev in /sys/class/power_supply/*; do
    case "$dev" in *BAT*) has_battery=true ;; esac
  done
  if $has_battery; then
    info "Battery found: TLP and thermald are used."
  else
    warn "No battery found: TLP and thermald stay installed but will do little."
  fi

  # SSD check for fstrim.timer
  local root_src parent rota
  root_src="$(findmnt -no SOURCE / 2>/dev/null || true)"
  parent="$(lsblk -ndo PKNAME "$root_src" 2>/dev/null | head -n 1 || true)"
  if [ -n "$parent" ] && [ -r "/sys/block/$parent/queue/rotational" ]; then
    rota="$(cat "/sys/block/$parent/queue/rotational")"
    if [ "$rota" = "0" ]; then
      ROOT_IS_SSD=true
      info "Root disk is an SSD: weekly TRIM (fstrim.timer) will be enabled."
    fi
  fi
}

# ---------------------------------------------------------------------------
# Step 1: APT non-free components
# ---------------------------------------------------------------------------

# True when a component list has contrib, non-free and non-free-firmware.
components_complete() {
  case " $1 " in *" contrib "*) ;; *) return 1 ;; esac
  case " $1 " in *" non-free "*) ;; *) return 1 ;; esac
  case " $1 " in *" non-free-firmware "*) ;; *) return 1 ;; esac
  return 0
}

enable_nonfree() {
  say "Step 1: Enable contrib, non-free and non-free-firmware in APT"
  if $DRY_RUN; then
    info "[dry-run] would add 'contrib non-free non-free-firmware' to the Debian APT sources"
    info "[dry-run] apt-get update"
    return 0
  fi

  local f before after changed=false already=false need_fix line
  for f in /etc/apt/sources.list /etc/apt/sources.list.d/*.sources /etc/apt/sources.list.d/*.list; do
    [ -f "$f" ] || continue
    case "$f" in
      *.sources)
        # DEB822 format (the Debian 13 default). Check every Components line
        # on its own: a file can have one line per suite (trixie, security).
        if grep -qE '^[[:space:]]*URIs:.*debian' "$f" && grep -qE '^[[:space:]]*Components:' "$f"; then
          need_fix=false
          while IFS= read -r line; do
            if ! components_complete "$line"; then
              need_fix=true
            fi
          done < <(sed -nE 's/^[[:space:]]*Components:[[:space:]]*//p' "$f")
          if $need_fix; then
            backup_file "$f"
            sed -i -E '/^[[:space:]]*Components:/ s/.*/Components: main contrib non-free non-free-firmware/' "$f"
            info "Enabled non-free components in $f"
            changed=true
          else
            already=true
          fi
        fi
        ;;
      *)
        # One-line format (sources.list and .list files).
        if grep -qE '^[[:space:]]*deb[[:space:]].*debian' "$f"; then
          before="$(sha256sum "$f" | cut -d' ' -f1)"
          backup_file "$f"
          perl -pi -e '
            if (/^\s*deb\s/ && /debian/) {
              my $has_c = /\bcontrib\b/ ? 1 : 0;
              my $has_n = /\bnon-free(?!-firmware)\b/ ? 1 : 0;
              my $has_f = /non-free-firmware/ ? 1 : 0;
              s/\s+$//;
              $_ .= " contrib" unless $has_c;
              $_ .= " non-free" unless $has_n;
              $_ .= " non-free-firmware" unless $has_f;
              $_ .= "\n";
            }
          ' "$f"
          after="$(sha256sum "$f" | cut -d' ' -f1)"
          if [ "$before" != "$after" ]; then
            info "Enabled non-free components in $f"
            changed=true
          else
            already=true
          fi
        fi
        ;;
    esac
  done

  if ! $changed; then
    if $already; then
      info "APT sources already include contrib, non-free and non-free-firmware."
    else
      warn "No Debian APT source file was found. Check /etc/apt/sources.list and /etc/apt/sources.list.d/ by hand. The install may fail if the non-free packages are not visible."
    fi
  fi

  DEBIAN_FRONTEND=noninteractive apt-get update
}

# ---------------------------------------------------------------------------
# Step 2: Packages
# ---------------------------------------------------------------------------

packages_base() {
  cat <<'EOF'
# X11 desktop base
xserver-xorg-core
xserver-xorg-input-libinput
xinit
xauth
x11-xserver-utils
x11-utils
x11-apps
xwallpaper
xdotool
picom
suckless-tools
fonts-go
fonts-liberation
fonts-dejavu-core
fontconfig
dbus-user-session
# Build tools for sxwm, sxbar and st
build-essential
git
pkg-config
libx11-dev
libxinerama-dev
libxcursor-dev
libxft-dev
libfontconfig1-dev
libfreetype-dev
# Login screen
greetd
tuigreet
# Audio: PipeWire and realtime support
# pipewire-audio is the Debian metapackage: wireplumber, pipewire-alsa,
# pipewire-pulse and libspa-0.2-bluetooth (Bluetooth audio).
pipewire-audio
pipewire
pipewire-alsa
pipewire-pulse
pipewire-jack
wireplumber
alsa-utils
pavucontrol
qpwgraph
rtkit
rt-tests
# Music tools
ardour
hydrogen
audacity
calf-plugins
lsp-plugins
x42-plugins
zam-plugins
# Laptop and system tools
tlp
thermald
zram-tools
smartmontools
# System health: automatic security updates, time sync, firmware checks
unattended-upgrades
systemd-timesyncd
fwupd
# Downloads and certificates
curl
ca-certificates
EOF
}

install_packages() {
  say "Step 2: Install packages"
  local pkgs=()
  mapfile -t pkgs < <(packages_base | grep -vE '^[[:space:]]*(#|$)')
  pkgs+=("${HW_PKGS[@]}")
  pkgs+=("linux-image-rt-amd64")

  if $DRY_RUN; then
    printf '[dry-run] apt-get install -y --no-install-recommends'
    printf ' %s' "${pkgs[@]}"
    printf '\n'
    return 0
  fi

  DEBIAN_FRONTEND=noninteractive apt-get update
  # Keep existing configuration files when a package asks on a re-run.
  local apt_opts=(-o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold)
  if ! DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends \
      "${apt_opts[@]}" install "${pkgs[@]}"; then
    # One bad package name must not stop the whole install. Retry one by one
    # and name the packages that really failed.
    warn "The full package install failed. Retrying each package on its own ..."
    local p failed=()
    for p in "${pkgs[@]}"; do
      DEBIAN_FRONTEND=noninteractive apt-get -y --no-install-recommends \
        "${apt_opts[@]}" install "$p" || failed+=("$p")
    done
    if [ "${#failed[@]}" -gt 0 ]; then
      warn "These packages could not be installed: ${failed[*]}"
      warn "The script continues with the other steps. Read the apt errors above."
    fi
  fi
}

# ---------------------------------------------------------------------------
# Step 3: Build sxwm, sxbar and st from pinned sources
# ---------------------------------------------------------------------------

clone_at() {
  local url="$1" commit="$2" dir="$3" got
  if [ ! -d "$dir/.git" ]; then
    git clone --quiet "$url" "$dir"
  fi
  git -C "$dir" fetch --quiet --tags origin || true
  git -C "$dir" checkout --quiet --detach "$commit"
  got="$(git -C "$dir" rev-parse HEAD)"
  [ "$got" = "$commit" ] || die "Expected commit $commit in $dir, found $got"
}

build_from_source() {
  say "Step 3: Build sxwm, sxbar and st from pinned sources"
  if $DRY_RUN; then
    info "[dry-run] clone sxwm @ $SXWM_COMMIT and run: make && make install"
    info "[dry-run] clone sxbar @ $SXBAR_COMMIT and run: make && make install"
    info "[dry-run] clone st @ $ST_COMMIT, copy files/st/config.h, run: make && make install"
    return 0
  fi

  mkdir -p "$SRC_DIR"

  clone_at "$SXWM_REPO" "$SXWM_COMMIT" "$SRC_DIR/sxwm"
  make -C "$SRC_DIR/sxwm" clean >/dev/null 2>&1 || true
  make -C "$SRC_DIR/sxwm"
  make -C "$SRC_DIR/sxwm" install
  info "sxwm installed to /usr/local/bin/sxwm"

  clone_at "$SXBAR_REPO" "$SXBAR_COMMIT" "$SRC_DIR/sxbar"
  make -C "$SRC_DIR/sxbar" clean >/dev/null 2>&1 || true
  make -C "$SRC_DIR/sxbar"
  make -C "$SRC_DIR/sxbar" install
  info "sxbar installed to /usr/local/bin/sxbar"

  clone_at "$ST_REPO" "$ST_COMMIT" "$SRC_DIR/st"
  make -C "$SRC_DIR/st" clean >/dev/null 2>&1 || true
  cp "$FILES/st/config.h" "$SRC_DIR/st/config.h"
  make -C "$SRC_DIR/st"
  make -C "$SRC_DIR/st" install
  info "st installed to /usr/local/bin/st"
}

# ---------------------------------------------------------------------------
# Step 4: Plan 9 cursor theme and Neko
# ---------------------------------------------------------------------------

install_cursor_and_neko() {
  say "Step 4: Install the Plan 9 cursor theme and the Neko cat"
  if $DRY_RUN; then
    info "[dry-run] clone xcursor-plan9 @ $PLAN9_COMMIT into /usr/share/icons/plan9"
    info "[dry-run] download Neko v0.1.46, check SHA-256 ($NEKO_SHA256), install /usr/local/bin/neko"
    return 0
  fi

  clone_at "$PLAN9_REPO" "$PLAN9_COMMIT" "$SRC_DIR/xcursor-plan9"
  if [ ! -d "$SRC_DIR/xcursor-plan9/cursors" ]; then
    die "xcursor-plan9 has no cursors directory (the repository layout changed)."
  fi
  # The cursor theme must contain cursors/, cursor.theme and index.theme at its top.
  install -d -m 755 /usr/share/icons/plan9
  cp -R "$SRC_DIR/xcursor-plan9/cursors" \
        "$SRC_DIR/xcursor-plan9/cursor.theme" \
        "$SRC_DIR/xcursor-plan9/index.theme" \
        /usr/share/icons/plan9/
  [ -f /usr/share/icons/plan9/cursors/left_ptr ] || die "Plan 9 cursor theme install failed."
  info "Plan 9 cursor theme installed to /usr/share/icons/plan9"

  local tmp
  tmp="$(mktemp)"
  curl -fsSL -o "$tmp" "$NEKO_URL" || { rm -f "$tmp"; die "Neko download failed: $NEKO_URL"; }
  echo "$NEKO_SHA256  $tmp" | sha256sum -c - || { rm -f "$tmp"; die "Neko checksum mismatch."; }
  gunzip -c "$tmp" > /usr/local/bin/neko
  chmod 755 /usr/local/bin/neko
  rm -f "$tmp"
  info "Neko installed to /usr/local/bin/neko"
}

# ---------------------------------------------------------------------------
# Step 5: System configuration files
# ---------------------------------------------------------------------------

install_system_files() {
  say "Step 5: Install system configuration files"

  run install -d -m 755 /usr/local/bin /usr/local/sbin /usr/local/share /usr/share/xsessions
  run install -d -m 755 /etc/greetd /etc/pipewire/pipewire.conf.d \
    /etc/wireplumber/wireplumber.conf.d /etc/security/limits.d \
    /etc/tlp.d /etc/sysctl.d /etc/default /etc/NetworkManager/conf.d \
    /etc/systemd/journald.conf.d /etc/kernel/postinst.d

  # Session scripts
  run install -m 755 "$FILES/system/sxwm-session" /usr/local/bin/sxwm-session
  run install -m 755 "$FILES/system/xclock-place" /usr/local/bin/xclock-place
  run install -m 755 "$FILES/system/t440-menu" /usr/local/bin/t440-menu
  run install -m 755 "$FILES/system/audio-safe" /usr/local/bin/audio-safe

  # X11 session entry (greetd/tuigreet reads /usr/share/xsessions)
  backup_file /usr/share/xsessions/sxwm.desktop
  run install -m 644 "$FILES/system/sxwm.desktop" /usr/share/xsessions/sxwm.desktop

  # Login screen
  backup_file /etc/greetd/config.toml
  run install -m 644 "$FILES/system/greetd.toml" /etc/greetd/config.toml

  # Audio: PipeWire clock, ESI U22 XT rules, realtime limits
  backup_file /etc/pipewire/pipewire.conf.d/92-t440.conf
  run install -m 644 "$FILES/system/92-t440.conf" /etc/pipewire/pipewire.conf.d/92-t440.conf
  backup_file /etc/wireplumber/wireplumber.conf.d/51-esi-u22xt-default.conf
  run install -m 644 "$FILES/system/51-esi-u22xt-default.conf" \
    /etc/wireplumber/wireplumber.conf.d/51-esi-u22xt-default.conf
  backup_file /etc/wireplumber/wireplumber.conf.d/52-esi-u22xt-no-suspend.conf
  run install -m 644 "$FILES/system/52-esi-u22xt-no-suspend.conf" \
    /etc/wireplumber/wireplumber.conf.d/52-esi-u22xt-no-suspend.conf
  backup_file /etc/security/limits.d/95-audio.conf
  run install -m 644 "$FILES/system/95-audio-limits.conf" /etc/security/limits.d/95-audio.conf
  backup_file /etc/default/t440-audio
  run install -m 644 "$FILES/system/t440-audio" /etc/default/t440-audio

  # Power and kernel tuning
  backup_file /etc/tlp.d/50-t440.conf
  run install -m 644 "$FILES/system/50-t440-tlp.conf" /etc/tlp.d/50-t440.conf
  backup_file /etc/sysctl.d/99-t440.conf
  run install -m 644 "$FILES/system/99-t440-sysctl.conf" /etc/sysctl.d/99-t440.conf
  backup_file /etc/default/zramswap
  run install -m 644 "$FILES/system/zramswap" /etc/default/zramswap
  backup_file /etc/NetworkManager/conf.d/50-t440-wifi-powersave.conf
  run install -m 644 "$FILES/system/50-t440-wifi-powersave.conf" \
    /etc/NetworkManager/conf.d/50-t440-wifi-powersave.conf

  # sxbar reads its config from /usr/local/share/sxbarc (build-time path).
  backup_file /usr/local/share/sxbarc
  run install -m 644 "$FILES/config/sxbarc" /usr/local/share/sxbarc

  # System health: automatic updates, persistent logs, disk health,
  # firmware update checks, and the GRUB default after a kernel update.
  backup_file /etc/apt/apt.conf.d/20auto-upgrades
  run install -m 644 "$FILES/system/20auto-upgrades" /etc/apt/apt.conf.d/20auto-upgrades
  backup_file /etc/systemd/journald.conf.d/50-t440.conf
  run install -m 644 "$FILES/system/50-t440-journald.conf" /etc/systemd/journald.conf.d/50-t440.conf
  backup_file /etc/smartd.conf
  run install -m 644 "$FILES/system/smartd.conf" /etc/smartd.conf
  backup_file /usr/local/sbin/t440-grub-rt-default
  run install -m 755 "$FILES/system/t440-grub-rt-default" /usr/local/sbin/t440-grub-rt-default
  backup_file /etc/kernel/postinst.d/zzz-t440-rt-default
  run install -m 755 "$FILES/system/zzz-t440-rt-default" /etc/kernel/postinst.d/zzz-t440-rt-default
}

# ---------------------------------------------------------------------------
# Step 6: User configuration files
# ---------------------------------------------------------------------------

install_home() {
  # install_home <source> <path relative to home> [mode]
  local src="$1" rel="$2" mode="${3:-0644}"
  backup_file "$TARGET_HOME/$rel"
  run install -m "$mode" -o "$TARGET_USER" -g "$TARGET_GROUP" "$src" "$TARGET_HOME/$rel"
}

install_home_files() {
  say "Step 6: Install user configuration for $TARGET_USER"

  run install -d -o "$TARGET_USER" -g "$TARGET_GROUP" -m 755 \
    "$TARGET_HOME/.config" \
    "$TARGET_HOME/.config/neko" \
    "$TARGET_HOME/.config/rice" \
    "$TARGET_HOME/Pictures" \
    "$TARGET_HOME/Pictures/Wallpapers"

  install_home "$FILES/config/sxwmrc" .config/sxwmrc
  install_home "$FILES/config/picom.conf" .config/picom.conf
  install_home "$FILES/config/Xresources" .Xresources
  install_home "$FILES/config/neko-init.filo" .config/neko/init.filo
  install_home "$FILES/config/audio.env" .config/rice/audio.env
  install_home "$FILES/system/xinitrc" .xinitrc 755

  # Make ~/.config/sxbarc point to the file sxbar really reads, so the user can
  # edit the bar config in their home directory.
  if $DRY_RUN; then
    info "[dry-run] ln -sfn /usr/local/share/sxbarc $TARGET_HOME/.config/sxbarc"
  else
    backup_file "$TARGET_HOME/.config/sxbarc"
    if [ -e "$TARGET_HOME/.config/sxbarc" ] && [ ! -L "$TARGET_HOME/.config/sxbarc" ]; then
      rm -f "$TARGET_HOME/.config/sxbarc"
    fi
    ln -sfn /usr/local/share/sxbarc "$TARGET_HOME/.config/sxbarc"
    chown -h "$TARGET_USER:$TARGET_GROUP" "$TARGET_HOME/.config/sxbarc"
  fi

  # Wallpapers
  local w
  for w in "$FILES"/wallpapers/*.png; do
    [ -r "$w" ] || continue
    backup_file "$TARGET_HOME/Pictures/Wallpapers/$(basename "$w")"
    run install -m 644 -o "$TARGET_USER" -g "$TARGET_GROUP" "$w" \
      "$TARGET_HOME/Pictures/Wallpapers/$(basename "$w")"
  done
}

# ---------------------------------------------------------------------------
# Step 7: Boot parameters and realtime kernel selection
# ---------------------------------------------------------------------------

# Print the GRUB menu index of the first realtime kernel entry.
grub_rt_entry() {
  [ -r /boot/grub/grub.cfg ] || return 1
  # First match wins (GRUB lists the newest kernel first), so the choice
  # stays the same when an older realtime kernel is also installed.
  awk '
    BEGIN { top = -1; subidx = -1; n = -1; in_sub = 0; found = "" }
    found != "" { next }
    /^}/ { in_sub = 0; next }
    /^menuentry / {
      top++
      if (!in_sub && $0 ~ /-rt-amd64/ && $0 !~ /recovery mode/) found = top
      next
    }
    /^submenu / { top++; subidx = top; in_sub = 1; n = -1; next }
    in_sub && /^[[:space:]]+menuentry / {
      n++
      if ($0 ~ /-rt-amd64/ && $0 !~ /recovery mode/) found = subidx ">" n
    }
    END { if (found != "") print found }
  ' /boot/grub/grub.cfg
}

# Print the GRUB_DEFAULT value from /etc/default/grub, without quotes.
grub_default_value() {
  [ -r /etc/default/grub ] || return 1
  sed -nE 's/^GRUB_DEFAULT=["'\'']?([^"'\'']*)["'\'']?[[:space:]]*$/\1/p' /etc/default/grub | tail -n 1
}

configure_boot() {
  say "Step 7: Kernel parameters (GRUB) and realtime kernel selection"

  if [ ! -f /etc/default/grub ]; then
    warn "/etc/default/grub not found. Add these kernel parameters by hand: threadirqs snd_hda_intel.power_save=0 mem_sleep_default=deep"
    return 0
  fi

  if $DRY_RUN; then
    info "[dry-run] add 'threadirqs snd_hda_intel.power_save=0 mem_sleep_default=deep' to GRUB_CMDLINE_LINUX_DEFAULT"
    info "[dry-run] run update-grub and make the *-rt-amd64 entry the default GRUB entry"
    return 0
  fi

  backup_file /etc/default/grub
  perl -0pi -e '
    s{^GRUB_CMDLINE_LINUX_DEFAULT="([^"]*)"}{
      my $v = $1;
      my @w = split /\s+/, $v;
      my %h = map { $_ => 1 } @w;
      for my $p ("threadirqs", "snd_hda_intel.power_save=0", "mem_sleep_default=deep") {
        push @w, $p unless $h{$p};
      }
      "GRUB_CMDLINE_LINUX_DEFAULT=\"" . join(" ", grep { length } @w) . "\"";
    }me
  ' /etc/default/grub
  info "Kernel parameters written to /etc/default/grub"

  if ! command -v update-grub >/dev/null 2>&1; then
    warn "update-grub not found. The new kernel parameters and the realtime kernel will not be active until GRUB is updated by hand."
    return 0
  fi

  update-grub

  # Make the realtime kernel the default GRUB entry, if one was generated.
  # Both kernels stay installed; the normal kernel remains in "Advanced options".
  if [ -r /boot/grub/grub.cfg ]; then
    local entry current
    entry="$(grub_rt_entry || true)"
    current="$(grub_default_value || true)"

    if [ -n "$entry" ]; then
      if [ "$current" = "$entry" ]; then
        info "GRUB default is already the realtime kernel (menu index $entry)."
      else
        if grep -q '^GRUB_DEFAULT=' /etc/default/grub; then
          sed -i -E "s|^GRUB_DEFAULT=.*|GRUB_DEFAULT=\"${entry}\"|" /etc/default/grub
        else
          printf 'GRUB_DEFAULT="%s"\n' "$entry" >> /etc/default/grub
        fi
        update-grub
        info "GRUB default entry set to the realtime kernel (menu index $entry)"
      fi
    else
      warn "No *-rt-amd64 entry found in /boot/grub/grub.cfg. Pick the realtime kernel in the GRUB 'Advanced options' menu at boot if needed."
    fi
  fi
}

# ---------------------------------------------------------------------------
# Step 8: Swap (8 GB disk swap, never partitions)
# ---------------------------------------------------------------------------

disk_swap_bytes() {
  # Count only disk swap: skip zram devices and anything that is not a
  # partition or a swap file.
  local total=0 name type size
  while read -r name type size; do
    [ -n "${name:-}" ] || continue
    case "$name" in *zram*) continue ;; esac
    case "${type:-}" in partition|file) ;; *) continue ;; esac
    case "${size:-}" in ''|*[!0-9]*) continue ;; esac
    total=$((total + size))
  done < <(swapon --show=NAME,TYPE,SIZE --bytes --noheadings 2>/dev/null || true)
  printf '%s' "$total"
}

swapfile_active() {
  local name
  while read -r name; do
    [ "$name" = "/swapfile" ] && return 0
  done < <(swapon --show=NAME --noheadings 2>/dev/null || true)
  return 1
}

add_swapfile_fstab() {
  [ -f /etc/fstab ] || return 0
  if grep -qE '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab; then
    return 0
  fi
  backup_file /etc/fstab
  run sh -c "printf '/swapfile none swap sw 0 0\n' >> /etc/fstab"
}

ensure_swap() {
  say "Step 8: Check swap (goal: 8 GiB disk swap, plus zram)"
  local have need avail
  have="$(disk_swap_bytes)"
  need=$((8 * 1024 * 1024 * 1024 - have))

  if [ "$need" -le 0 ]; then
    info "Disk swap is already $((have / 1024 / 1024)) MiB: OK."
    return 0
  fi

  # A /swapfile from an earlier run may be inactive (for example after a
  # crash or when it is not in /etc/fstab). Activate it, then count again.
  if [ -e /swapfile ]; then
    if ! $DRY_RUN && [ ! -f /swapfile ]; then
      warn "/swapfile exists but is not a regular file. Not touching it. Check 'swapon --show' and /etc/fstab by hand."
      return 0
    fi
    if ! swapfile_active; then
      info "/swapfile exists but is not active. Activating it ..."
      if $DRY_RUN; then
        info "[dry-run] swapon /swapfile"
      elif ! run swapon /swapfile; then
        warn "Could not activate /swapfile. Check it by hand with 'swapon /swapfile' (it may need 'mkswap /swapfile' first). Swap was NOT changed."
        return 0
      fi
    fi
    if ! grep -qE '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab 2>/dev/null; then
      info "Adding /swapfile to /etc/fstab ..."
      add_swapfile_fstab
    fi
    have="$(disk_swap_bytes)"
    need=$((8 * 1024 * 1024 * 1024 - have))
    if [ "$need" -le 0 ]; then
      info "Disk swap is $((have / 1024 / 1024)) MiB (with /swapfile): OK."
      return 0
    fi
    warn "/swapfile exists, but active disk swap is only $((have / 1024 / 1024)) MiB. Not touching /swapfile. Check 'swapon --show' and /etc/fstab by hand."
    return 0
  fi

  avail="$(df --output=avail -B1 / | tail -n 1 | tr -d ' ')"
  if [ "$avail" -lt $((need + 2 * 1024 * 1024 * 1024)) ]; then
    warn "Not enough free space to add a $((need / 1024 / 1024)) MiB swap file with 2 GiB headroom (free: $((avail / 1024 / 1024)) MiB). Swap was NOT changed."
    warn "To get 8 GiB swap, reinstall Debian and set 8 GiB swap in the installer, or shrink a partition by hand."
    return 0
  fi

  if $DRY_RUN; then
    info "[dry-run] would create /swapfile of $((need / 1024 / 1024)) MiB, activate it, and add it to /etc/fstab"
    return 0
  fi

  info "Creating /swapfile of $((need / 1024 / 1024)) MiB on / ..."
  if ! create_swapfile "$need" "$((need / 1024 / 1024))"; then
    warn "Could not create and activate /swapfile. Swap was NOT changed. Check free space and 'dmesg' by hand."
    return 0
  fi
  backup_file /etc/fstab
  if ! grep -qE '^[[:space:]]*/swapfile[[:space:]]' /etc/fstab; then
    printf '/swapfile none swap sw 0 0\n' >> /etc/fstab
  fi
  info "/swapfile created and added to /etc/fstab"
}

# Create /swapfile (bytes, and the same size in MiB), run mkswap and swapon.
# fallocate is fast, but on some filesystems swapon rejects a preallocated
# file ("swapfile has holes"). In that case, make the file again with dd.
# The kernel's swapon(8) and the Debian wiki "Swap" page call dd with
# /dev/zero the portable way to create a swap file.
create_swapfile() {
  local bytes="$1" mib="$2"
  rm -f /swapfile
  if fallocate -l "$bytes" /swapfile 2>/dev/null; then
    chmod 600 /swapfile
    if mkswap /swapfile >/dev/null 2>&1 && swapon /swapfile 2>/dev/null; then
      return 0
    fi
    warn "The kernel refused the fallocate file (it may contain holes). Recreating /swapfile with dd, this takes a while ..."
  fi
  rm -f /swapfile
  dd if=/dev/zero of=/swapfile bs=1M count="$mib" status=none || { rm -f /swapfile; return 1; }
  chmod 600 /swapfile
  mkswap /swapfile >/dev/null || { rm -f /swapfile; return 1; }
  swapon /swapfile || { rm -f /swapfile; return 1; }
  return 0
}

# ---------------------------------------------------------------------------
# Step 9: Services
# ---------------------------------------------------------------------------

configure_services() {
  say "Step 9: Enable services and apply tuning"

  # greetd runs the greeter as user _greetd. The Debian package normally
  # creates this user; create it only if it is missing.
  if ! getent group _greetd >/dev/null 2>&1; then
    run addgroup --system _greetd
  fi
  if ! id _greetd >/dev/null 2>&1; then
    run adduser --system --ingroup _greetd --home /var/lib/greetd --no-create-home --shell /usr/sbin/nologin _greetd
  fi
  run install -d -o _greetd -g _greetd -m 750 /var/cache/tuigreet

  try_run systemctl daemon-reload
  # greetd starts on the next boot, not now: starting it during an X
  # session can fail or take over the display.
  try_run systemctl enable greetd.service
  try_run systemctl enable --now tlp.service
  try_run systemctl enable --now thermald.service
  try_run systemctl enable --now zramswap.service
  if $ROOT_IS_SSD; then
    try_run systemctl enable --now fstrim.timer
  fi
  if systemctl list-unit-files rtkit-daemon.service >/dev/null 2>&1; then
    try_run systemctl enable --now rtkit-daemon.service
  fi

  # System health: daily automatic updates, firmware update check, disk
  # health monitor, and time sync (if systemd-timesyncd is installed).
  try_run systemctl enable --now apt-daily.timer
  try_run systemctl enable --now apt-daily-upgrade.timer
  try_run systemctl enable --now fwupd-refresh.timer
  try_run systemctl enable --now smartmontools.service
  if systemctl list-unit-files systemd-timesyncd.service >/dev/null 2>&1; then
    try_run systemctl enable --now systemd-timesyncd.service
  fi
  try_run systemctl restart systemd-journald

  # Realtime limits for the audio group.
  if getent group audio >/dev/null 2>&1; then
    run usermod -aG audio "$TARGET_USER"
  fi

  # Apply sysctl now (also applied at every boot).
  try_run sysctl --system >/dev/null

  # VA-API driver name for Intel graphics: haswell needs i965, not iHD.
  if $GPU_INTEL; then
    if $DRY_RUN; then
      info "[dry-run] add LIBVA_DRIVER_NAME=i965 to /etc/environment"
    elif [ ! -f /etc/environment ]; then
      install -m 644 /dev/null /etc/environment
      printf 'LIBVA_DRIVER_NAME=i965\n' > /etc/environment
    elif ! grep -q '^LIBVA_DRIVER_NAME=' /etc/environment; then
      backup_file /etc/environment
      # Make sure the new line starts on a new line.
      if [ -s /etc/environment ] && [ -n "$(tail -c 1 /etc/environment)" ]; then
        printf '\n' >> /etc/environment
      fi
      printf 'LIBVA_DRIVER_NAME=i965\n' >> /etc/environment
    fi
  fi
}

# ---------------------------------------------------------------------------
# Verification
# ---------------------------------------------------------------------------

cmd_exists() { command -v "$1" >/dev/null 2>&1; }
pkg_installed() { dpkg-query -W -f='${Status}\n' "$1" 2>/dev/null | grep 'install ok installed' >/dev/null 2>&1; }
rt_kernel_present() { ls /boot/vmlinuz-*-rt-amd64 >/dev/null 2>&1; }
microcode_present() { pkg_installed intel-microcode || pkg_installed amd64-microcode; }
swap_enough() { [ "$(disk_swap_bytes)" -ge 8589934592 ]; }
swappiness_ok() { [ "$(sysctl -n vm.swappiness 2>/dev/null || true)" = "100" ]; }
greetd_uses_tuigreet() { grep -q 'tuigreet' /etc/greetd/config.toml; }
grub_params_ok() {
  [ -r /etc/default/grub ] || return 1
  local value
  value="$(sed -nE 's/^GRUB_CMDLINE_LINUX_DEFAULT="([^"]*)".*/\1/p' /etc/default/grub | tail -n 1)"
  case " $value " in *" threadirqs "*) ;; *) return 1 ;; esac
  case " $value " in *" snd_hda_intel.power_save=0 "*) ;; *) return 1 ;; esac
  case " $value " in *" mem_sleep_default=deep "*) ;; *) return 1 ;; esac
  return 0
}
grub_default_is_rt() {
  local entry current
  entry="$(grub_rt_entry || true)"
  current="$(grub_default_value || true)"
  [ -n "$entry" ] && [ "$current" = "$entry" ]
}
unattended_ok() {
  [ -r /etc/apt/apt.conf.d/20auto-upgrades ] || return 1
  grep -q 'Unattended-Upgrade "1"' /etc/apt/apt.conf.d/20auto-upgrades || return 1
  grep -q 'Update-Package-Lists "1"' /etc/apt/apt.conf.d/20auto-upgrades || return 1
  [ -r /etc/apt/apt.conf.d/50unattended-upgrades ] || return 1
}
time_sync_ok() {
  local unit
  for unit in systemd-timesyncd.service chrony.service ntpsec.service ntp.service; do
    if systemctl is-enabled --quiet "$unit" 2>/dev/null; then
      return 0
    fi
  done
  return 1
}

check() {
  local desc="$1"; shift
  if "$@" >/dev/null 2>&1; then
    printf '[ OK ] %s\n' "$desc"
  else
    printf '[FAIL] %s\n' "$desc"
    CHECKS_FAILED=$((CHECKS_FAILED + 1))
  fi
}

check_all() {
  CHECKS_FAILED=0
  say "Verification checks"
  local c p

  for c in sxwm sxbar st xclock xdotool xwallpaper picom dmenu_run dmenu_path \
           greetd tuigreet neko wpctl pw-metadata audio-safe sxwm-session t440-menu; do
    check "command: $c" cmd_exists "$c"
  done

  for c in \
    /usr/local/share/sxbarc \
    /usr/share/xsessions/sxwm.desktop \
    /etc/greetd/config.toml \
    /etc/pipewire/pipewire.conf.d/92-t440.conf \
    /etc/wireplumber/wireplumber.conf.d/51-esi-u22xt-default.conf \
    /etc/wireplumber/wireplumber.conf.d/52-esi-u22xt-no-suspend.conf \
    /etc/security/limits.d/95-audio.conf \
    /etc/tlp.d/50-t440.conf \
    /etc/sysctl.d/99-t440.conf \
    /etc/default/zramswap \
    /etc/NetworkManager/conf.d/50-t440-wifi-powersave.conf \
    /etc/apt/apt.conf.d/20auto-upgrades \
    /etc/systemd/journald.conf.d/50-t440.conf \
    /etc/smartd.conf \
    /usr/local/sbin/t440-grub-rt-default \
    /etc/kernel/postinst.d/zzz-t440-rt-default \
    /usr/share/fonts/fonts-go/Go-Mono.ttf \
    /usr/share/icons/plan9/cursors/left_ptr \
    /usr/share/icons/plan9/cursor.theme; do
    check "file: $c" test -e "$c"
  done

  check "user config: ~/.config/sxwmrc" test -f "$TARGET_HOME/.config/sxwmrc"
  check "user config: ~/.config/sxbarc -> /usr/local/share/sxbarc" test -L "$TARGET_HOME/.config/sxbarc"
  check "user config: ~/.config/picom.conf" test -f "$TARGET_HOME/.config/picom.conf"
  check "user config: ~/.config/neko/init.filo" test -f "$TARGET_HOME/.config/neko/init.filo"
  check "user config: ~/.config/rice/audio.env" test -f "$TARGET_HOME/.config/rice/audio.env"
  check "user config: ~/.Xresources" test -f "$TARGET_HOME/.Xresources"
  check "user config: ~/.xinitrc" test -f "$TARGET_HOME/.xinitrc"
  check "wallpaper: unix-thinkpad-cat.png" test -f "$TARGET_HOME/Pictures/Wallpapers/unix-thinkpad-cat.png"
  check "wallpaper: plan9-cat-lines.png" test -f "$TARGET_HOME/Pictures/Wallpapers/plan9-cat-lines.png"
  check "wallpaper: ascii-landscape-cat.png" test -f "$TARGET_HOME/Pictures/Wallpapers/ascii-landscape-cat.png"

  check "greetd uses tuigreet" greetd_uses_tuigreet
  check "realtime kernel image present" rt_kernel_present
  check "CPU microcode package installed" microcode_present
  check "disk swap is at least 8 GiB (zram not counted)" swap_enough
  check "sysctl vm.swappiness = 100" swappiness_ok
  check "GRUB kernel parameters present" grub_params_ok
  check "GRUB default entry is the realtime kernel" grub_default_is_rt
  check "automatic security updates configured" unattended_ok
  check "persistent system log configured" grep -q '^Storage=persistent' /etc/systemd/journald.conf.d/50-t440.conf
  check "time sync enabled" time_sync_ok

  for p in $(printf '%s\n' "${HW_PKGS[@]}" | sort -u); do
    check "hardware package: $p" pkg_installed "$p"
  done
  for p in pipewire-audio pipewire pipewire-alsa pipewire-pulse pipewire-jack wireplumber \
           rtkit ardour hydrogen audacity calf-plugins lsp-plugins \
           x42-plugins zam-plugins tlp thermald zram-tools smartmontools \
           unattended-upgrades fwupd; do
    check "package: $p" pkg_installed "$p"
  done

  check "service enabled: greetd" systemctl is-enabled --quiet greetd.service
  check "service enabled: tlp" systemctl is-enabled --quiet tlp.service
  check "service enabled: thermald" systemctl is-enabled --quiet thermald.service
  check "service enabled: zramswap" systemctl is-enabled --quiet zramswap.service
  # greetd is not checked here: it starts only after the reboot.
  check "service active: tlp" systemctl is-active --quiet tlp.service
  check "service active: thermald" systemctl is-active --quiet thermald.service
  check "service active: zramswap" systemctl is-active --quiet zramswap.service
  check "service active: smartmontools (smartd)" systemctl is-active --quiet smartmontools.service
  check "timer enabled: apt-daily-upgrade.timer" systemctl is-enabled --quiet apt-daily-upgrade.timer
  check "timer enabled: fwupd-refresh.timer" systemctl is-enabled --quiet fwupd-refresh.timer
  if $ROOT_IS_SSD; then
    check "timer enabled: fstrim.timer" systemctl is-enabled --quiet fstrim.timer
  fi

  # Warnings only (never count as failures)
  if ! id -nG "$TARGET_USER" 2>/dev/null | grep -w audio >/dev/null 2>&1; then
    warn "$TARGET_USER is not in the audio group yet (log out and in after setup, or run: sudo usermod -aG audio $TARGET_USER)"
  fi
  case "$(uname -r)" in
    *-rt-amd64) ;;
    *) info "Note: the running kernel is $(uname -r). Reboot to start the realtime kernel." ;;
  esac

  if [ "$CHECKS_FAILED" -eq 0 ]; then
    say "All checks passed."
    return 0
  fi
  say "$CHECKS_FAILED check(s) failed. Read the lines marked [FAIL] above."
  return 1
}

# ---------------------------------------------------------------------------
# Main
# ---------------------------------------------------------------------------

main() {
  case "${1:-}" in
    -h|--help) usage; exit 0 ;;
    --dry-run) DRY_RUN=true ;;
    --check) CHECK_ONLY=true ;;
    "") ;;
    *) usage >&2; exit 2 ;;
  esac

  check_root_and_os
  detect_hardware

  if $CHECK_ONLY; then
    check_all || exit 1
  fi

  enable_nonfree
  install_packages
  build_from_source
  install_cursor_and_neko
  install_system_files
  install_home_files
  configure_boot
  ensure_swap
  configure_services

  if $DRY_RUN; then
    say "Dry run complete. Nothing was changed."
    exit 0
  fi

  if check_all; then
    say "Setup complete. Reboot now to start greetd/tuigreet and the realtime kernel."
  else
    warn "Setup finished, but some checks failed. Read the lines marked [FAIL] above and the log: $LOG"
    exit 1
  fi
}

main "$@"
