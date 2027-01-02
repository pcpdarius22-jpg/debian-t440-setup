# ThinkPad T440 - Debian 13 desktop setup

A safe setup script for a fresh **Debian 13 (trixie) amd64** install on a
ThinkPad T440 (i5-4300U, Intel HD 4400, 12 GB RAM, 500 GB SSD).

It builds the same desktop you had in the NixOS configuration
(`nixos-t440-rice`): **sxwm**, **sxbar**, **st**, **xclock**, **picom**,
the **Plan 9 cursor**, the **Neko cat**, Go Mono font, Unix-art wallpapers,
a `greetd` + `tuigreet` login screen, an 8 GB disk swap, zram, TLP,
thermald, PipeWire with the ESI U22 XT rules, and the realtime kernel.
It also sets up a basic safety net: daily automatic security updates,
persistent logs, disk health monitoring, firmware update checks and time sync.

## What it does not do

- It **never partitions, formats, or wipes a disk**. Make the partitions in
  the Debian installer yourself.
- It does **not** encrypt anything. Fresh install: single system, no
  encryption, **8 GB swap** in the installer.
- It does not change boot entries or the bootloader. It only adds kernel
  parameters to `/etc/default/grub` and runs `update-grub`.
- If disk swap is smaller than 8 GiB, it creates a `/swapfile` (only when
  there is enough free space). It never touches partitions.

## Before you start

1. Install Debian 13 amd64 (standard install). In the installer:
   - single system, no encryption
   - create your normal user (with sudo)
   - set **8 GB swap**
   - do not select a desktop task (this script installs the X11 base)
2. Log in to the text console and make sure the network works
   (`ping -c1 deb.debian.org`).
3. Copy this folder to the laptop, for example `~/t440-setup`.
4. Read the steps below, then run the script.

## Quick start

```sh
cd ~/t440-setup
sudo ./setup-t440.sh --dry-run   # show the plan, change nothing
sudo ./setup-t440.sh             # install everything
sudo reboot
```

If you have no `sudo`, run the script as root and name the user account:
`TARGET_USER=yourname ./setup-t440.sh`. Without a name, the script uses the
only normal user account it finds.

After the reboot you see the **tuigreet** text login on VT 7 (also on the
screen after boot). Log in -> sxwm starts. To check the result later:

```sh
sudo ./setup-t440.sh --check
```

All output is also saved in `/var/log/setup-t440.log`.

## What the script does, step by step

### Step 1 - Enable non-free APT components

Adds `contrib non-free non-free-firmware` to the Debian APT sources, in both
formats: `/etc/apt/sources.list` and DEB822 `.sources` files (the Debian 13
default is DEB822). This is needed for `intel-microcode` and the firmware
packages. Then it runs `apt-get update`.

Source: Debian Wiki "SourcesList" and "Firmware".

### Step 2 - Install packages

- **X11 base**: `xserver-xorg-core`, `xserver-xorg-input-libinput`, `xinit`,
  `xauth`, `x11-xserver-utils`, `x11-utils`, `x11-apps` (gives `xclock`),
  `xwallpaper`, `xdotool`, `picom`, `suckless-tools` (gives `dmenu`,
  `dmenu_run`, `dmenu_path`), `fonts-go` (Go Mono), `fonts-liberation`,
  `fonts-dejavu-core`, `fontconfig`, `dbus-user-session`.
- **Build tools**: `build-essential`, `git`, `pkg-config`, and the X11
  development headers for sxwm, sxbar and st.
- **Login**: `greetd` and `tuigreet`.
- **Audio**: `pipewire-audio` (the Debian metapackage: `wireplumber`,
  `pipewire-alsa`, `pipewire-pulse` and `libspa-0.2-bluetooth` for Bluetooth
  audio), `pipewire`, `pipewire-alsa`, `pipewire-pulse`, `pipewire-jack`,
  `wireplumber`, `alsa-utils`, `pavucontrol`, `qpwgraph`, `rtkit`, `rt-tests`.
- **Music tools**: `ardour`, `hydrogen`, `audacity`, `calf-plugins`,
  `lsp-plugins`, `x42-plugins`, `zam-plugins`.
- **Laptop**: `tlp`, `thermald`, `zram-tools`, `smartmontools`.
- **System health**: `unattended-upgrades` (daily automatic updates),
  `systemd-timesyncd` (clock sync), `fwupd` (firmware update checks).
- **Kernel**: `linux-image-rt-amd64` (the realtime kernel).

On Debian 13, `dmenu` is a virtual package. The real package is
`suckless-tools`; the script installs that.

If the one big `apt-get install` command fails, the script tries each
package on its own and prints the names of the packages that failed. The
other steps still run, and `--check` names the missing packages at the end.

Source for `pipewire-audio`: Debian Wiki "PipeWire" (recommended metapackage
on Debian 12 and newer; it also removes PulseAudio to avoid conflicts).

#### Hardware detection

The script reads `/proc/cpuinfo`, `/sys/bus/pci/devices` and
`/sys/class/power_supply` and then installs the right packages:

| Hardware | Package(s) |
| --- | --- |
| Intel CPU (this T440) | `intel-microcode` |
| AMD CPU | `amd64-microcode` |
| Intel GPU (HD 4400) | `xserver-xorg-video-intel`, `i965-va-driver`, `vainfo` |
| AMD GPU | `xserver-xorg-video-amdgpu`, `firmware-amd-graphics` |
| NVIDIA GPU | `xserver-xorg-video-nouveau` + warning (proprietary driver is not automatic) |
| Intel Wi-Fi / Bluetooth (7260) | `firmware-iwlwifi` |
| Realtek / Atheros / Broadcom / MediaTek Wi-Fi | the matching `firmware-*` package |
| Laptop battery | TLP + thermald |
| SSD root disk | `fstrim.timer` (weekly TRIM) |

`firmware-misc-nonfree` is always installed (from the NixOS
`enableRedistributableFirmware` setting).

Source: NixOS `system/foundation.nix` in `nixos-t440-rice` and Debian
package pages on packages.debian.org (trixie).

### Step 3 - Build sxwm, sxbar and st from pinned sources

Debian 13 has no `sxwm`, `sxbar`, or custom `st` package. The script clones
the exact commits and builds them into `/usr/local`:

| Program | Repository | Commit |
| --- | --- | --- |
| sxwm | github.com/uint23/sxwm | `f121814d4aaf084f634a0fc1438a69649582a461` |
| sxbar | github.com/uint23/sxbar | `2fe788d4953da799660b87c6b1b8698e226b6d95` |
| st | git.suckless.org/st | `fdaadd5b1e1bc900769b3c38031c0a658e5cd4da` |

For st the script uses [`files/st/config.h`](files/st/config.h): the Go Mono
font and the T440 colour palette. The source stays in
`/usr/local/src/t440-setup/` so you can change the config and run
`make && sudo make install` again.

Source: README and Makefiles of the three projects.

### Step 4 - Plan 9 cursor and Neko

- **Plan 9 cursor**: cloned from
  `github.com/wintermute-cell/xcursor-plan9` at commit
  `e0a605c16aff63f8eb958a8415441bf82de09245` and installed to
  `/usr/share/icons/plan9/` (with `cursors/`, `cursor.theme`,
  `index.theme` at the top, as the repository's `default.nix` does).
  The README of that repository does not give the right install path.
- **Neko**: prebuilt Linux binary **v0.1.46** from
  `github.com/crgimenes/neko`, installed to `/usr/local/bin/neko`.
  The SHA-256 checksum is checked before install. A prebuilt binary is used
  because the source needs Go 1.27.5 while Debian 13 has Go 1.24.
  Note: Neko is a **separate animated program**, not part of the cursor
  theme. Its config is `~/.config/neko/init.filo` (quiet, mouse clicks pass
  through, scale 2, speed 2).

### Step 5 and 6 - Configuration files

System files:

| Installed path | Source (this repo) |
| --- | --- |
| `/usr/local/bin/sxwm-session` | `files/system/sxwm-session` |
| `/usr/local/bin/xclock-place` | `files/system/xclock-place` |
| `/usr/local/bin/t440-menu` | `files/system/t440-menu` |
| `/usr/local/bin/audio-safe` | `files/system/audio-safe` |
| `/usr/share/xsessions/sxwm.desktop` | `files/system/sxwm.desktop` |
| `/etc/greetd/config.toml` | `files/system/greetd.toml` |
| `/etc/pipewire/pipewire.conf.d/92-t440.conf` | `files/system/92-t440.conf` |
| `/etc/wireplumber/wireplumber.conf.d/51-esi-u22xt-default.conf` | `files/system/51-esi-u22xt-default.conf` |
| `/etc/wireplumber/wireplumber.conf.d/52-esi-u22xt-no-suspend.conf` | `files/system/52-esi-u22xt-no-suspend.conf` |
| `/etc/security/limits.d/95-audio.conf` | `files/system/95-audio-limits.conf` |
| `/etc/default/t440-audio` | `files/system/t440-audio` |
| `/etc/tlp.d/50-t440.conf` | `files/system/50-t440-tlp.conf` |
| `/etc/sysctl.d/99-t440.conf` | `files/system/99-t440-sysctl.conf` |
| `/etc/default/zramswap` | `files/system/zramswap` |
| `/etc/NetworkManager/conf.d/50-t440-wifi-powersave.conf` | `files/system/50-t440-wifi-powersave.conf` |
| `/usr/local/share/sxbarc` | `files/config/sxbarc` |
| `/etc/apt/apt.conf.d/20auto-upgrades` | `files/system/20auto-upgrades` |
| `/etc/systemd/journald.conf.d/50-t440.conf` | `files/system/50-t440-journald.conf` |
| `/etc/smartd.conf` | `files/system/smartd.conf` |
| `/usr/local/sbin/t440-grub-rt-default` | `files/system/t440-grub-rt-default` |
| `/etc/kernel/postinst.d/zzz-t440-rt-default` | `files/system/zzz-t440-rt-default` |

User files (for the user who ran `sudo`):

| Installed path | Source (this repo) |
| --- | --- |
| `~/.config/sxwmrc` | `files/config/sxwmrc` |
| `~/.config/sxbarc` -> symlink to `/usr/local/share/sxbarc` | `files/config/sxbarc` |
| `~/.config/picom.conf` | `files/config/picom.conf` |
| `~/.config/neko/init.filo` | `files/config/neko-init.filo` |
| `~/.config/rice/audio.env` | `files/config/audio.env` |
| `~/.Xresources` | `files/config/Xresources` |
| `~/.xinitrc` | `files/system/xinitrc` |
| `~/Pictures/Wallpapers/*.png` | `files/wallpapers/` |

Every file that is overwritten is first backed up to
`/var/backups/setup-t440/<date>/...`.

Why these files exist:

- **`sxwm-session`** starts the desktop: X resources (Plan 9 cursor), keyboard
  repeat, wallpaper (`xwallpaper`), picom, `sxbar`, `xclock-place`, `neko`,
  then `exec sxwm`.
- **`xclock-place`** starts `xclock` and moves it to the **top-right corner**.
  sxwm centres every new floating window, so `-geometry` alone is not enough.
  It waits for the `XClock` window, then uses `xdotool windowmove`.
- **`sxwmrc`** is based on the pinned `default_sxwmrc`, with the palette from
  the old dotfiles (`#171717 #5f6058 #717394 #ead5d2 #fffde0`) and:
  - `should_float` includes `xclock`, `XClock`, `Neko`, `pcmanfm`, `nsxiv`
  - `Super+Return` -> `st`
  - `Super+P` -> `t440-menu` (the application menu)
  - volume keys -> `wpctl` (PipeWire)
- **`sxbarc`** uses Go Mono, the same palette, and modules: clock, date,
  battery (`BAT0`), volume (`wpctl`), CPU, memory, and workspaces.
  sxbar reads its config from the build-time path `/usr/local/share/sxbarc`,
  so `~/.config/sxbarc` is a symlink to that file.
- **`picom.conf`** uses `backend = "xrender"` with shadows only (no blur):
  stable and light on the HD 4400.
- **`greetd.toml`** runs tuigreet on VT 7 with `/usr/share/xsessions`; the
  session `sxwm.desktop` runs `sxwm-session`.
- **PipeWire / WirePlumber**: 48 kHz only, quantum 512 (about 10.7 ms),
  max-quantum 1024. The ESI U22 XT becomes the default sink and never
  suspends when idle. Limits for the `audio` group: rtprio 95, memlock
  unlimited, nice -11.
- **TLP**: schedutil governor, balance_performance on AC,
  balance_power on battery, Wi-Fi power saving off, USB autosuspend off,
  charge thresholds 75/80 on BAT0 and BAT1.
- **sysctl**: swappiness 100, page-cluster 0, dirty writeback 15 s,
  nmi_watchdog 0, SysRq on.
- **zram**: 25% of RAM, lz4, priority 100 (before the disk swap).
- **NetworkManager**: Wi-Fi power saving off (same value as TLP).

Sources: `nixos-t440-rice` (`system/audio.nix`, `system/power.nix`,
`system/foundation.nix`), sxwm `default_sxwmrc` and `parser.c`, sxbar
`default_sxbarc` and `src/parser.c`, Neko `neko_init-sample.filo`,
greetd default `config.toml`, tuigreet 0.9.1 `--help`.

### Step 7 - Boot parameters and the realtime kernel

Adds these kernel parameters to `GRUB_CMDLINE_LINUX_DEFAULT`:

- `threadirqs` - threaded interrupt handlers (from the NixOS config)
- `snd_hda_intel.power_save=0` - stop the HDA codec sleep/wake clicks
- `mem_sleep_default=deep` - use deep suspend (from the NixOS config)

`preempt=full` from the NixOS config is not added: the Debian realtime kernel
is already fully preemptible.

The script then runs `update-grub`, finds the `*-rt-amd64` entry inside the
GRUB "Advanced options" submenu, and makes it the default with
`GRUB_DEFAULT="<submenu>><entry>"`. The normal kernel stays installed in that
menu as a fallback. If the entry cannot be found, the script prints a warning
and you can pick the realtime kernel at boot with "Advanced options".
On a second run the script checks `GRUB_DEFAULT` first. If it already points
to the realtime kernel, it does not change the file or run `update-grub` again.
It picks the first realtime entry in the menu (the newest kernel).

GRUB looks up the entry by position (`1>0`). If a normal kernel update
installs a kernel newer than the realtime kernel, `1>0` would point to the
normal kernel again. To prevent that, the script installs a small kernel
post-install hook (`/etc/kernel/postinst.d/zzz-t440-rt-default`). After every
kernel install or update it runs `/usr/local/sbin/t440-grub-rt-default`, which
sets `GRUB_DEFAULT` back to the first realtime entry and runs `update-grub`
only when the value changed.

### Step 8 - Swap

Goal: 8 GiB of disk swap, in addition to zram.

- If disk swap (zram not counted) is already 8 GiB or more: nothing to do.
- If it is smaller: the script creates `/swapfile` with the missing size,
  turns it on, and adds it to `/etc/fstab`. This needs enough free space
  plus 2 GiB headroom. If there is not enough space, the script warns and
  changes nothing. In that case, reinstall Debian and set 8 GB swap in the
  installer (the safe way).
- The swap file is made with `fallocate` first, because it is fast. On some
  file systems the kernel then refuses to use the file (`swapon` reports
  holes in it). If that happens, the script deletes the file and makes it
  again with `dd` and `/dev/zero` (slow but safe). If the file still cannot
  be turned on, the script deletes it, warns, and changes nothing else.
  Source: Debian Wiki "Swap" and `swapon(8)`.
- If `/swapfile` already exists but is not active, the script turns it on,
  adds it to `/etc/fstab` if that line is missing, and counts the disk swap
  again. It never resizes or deletes an existing `/swapfile`.
- Swap counting reads `swapon --show` and skips zram devices.
- Hibernation is not configured on purpose: a failed resume is a common way
  to lose a working system.

### Step 9 - Services and system health

Enables `greetd`, `tlp`, `thermald`, `zramswap`, `rtkit-daemon`, and
`fstrim.timer` (SSD only). Adds your user to the `audio` group. Applies
`sysctl --system`. Adds `LIBVA_DRIVER_NAME=i965` to `/etc/environment` on
Intel graphics (Haswell needs i965, not iHD). If `/etc/environment` is
missing, the script creates it.

System health (the safety net):

- **Automatic updates**: `unattended-upgrades` is installed and
  `/etc/apt/apt.conf.d/20auto-upgrades` turns on daily unattended upgrades.
  Debian's default `/etc/apt/apt.conf.d/50unattended-upgrades` installs
  security and stable updates. The script enables the timers
  `apt-daily.timer` and `apt-daily-upgrade.timer`. It does **not** reboot
  automatically and does **not** remove packages automatically.
- **Persistent log**: `/etc/systemd/journald.conf.d/50-t440.conf` sets
  `Storage=persistent` and `SystemMaxUse=200M`. The log survives a reboot, so
  you can still read it after a problem. `systemd-journald` is restarted.
- **Disk health**: `/etc/smartd.conf` watches all disks with `smartd`
  (`DEVICESCAN`, standby disks are not woken). The service is
  `smartmontools.service` on Debian 13 (alias `smartd.service`). Warnings go
  to the system log and `root`.
- **Firmware update checks**: `fwupd` is installed and
  `fwupd-refresh.timer` checks LVFS once a day. It only checks, it does not
  install. To see and install updates, on AC power: `sudo fwupdmgr refresh
  --force`, `sudo fwupdmgr get-updates`, then `sudo fwupdmgr update`. A
  firmware update needs a reboot. Do not start one on low battery.
- **Time sync**: `systemd-timesyncd` is installed and enabled.

`--check` tests that `tlp`, `thermald`, `zramswap` and `smartmontools` are
enabled and active, that the daily upgrade and firmware timers are enabled,
that automatic updates and the persistent log are configured, and that time
sync is enabled. It does not test `greetd` yet, because `greetd` starts after
the first reboot.

## Using the desktop

- `Super+Return` - terminal (`st`)
- `Super+P` - application menu
- `Super+j` / `Super+k` - focus next / previous window
- `Super+1..9` - switch workspace; `Super+Shift+1..9` - move window there
- `Super+Space` - toggle floating; `Super+Shift+F` - fullscreen; `Super+m` - monocle layout
- `Super+Shift+Q` - close window; `Super+Shift+E` - leave sxwm
- `Super+r` - reload `~/.config/sxwmrc`
- Volume keys - `wpctl` on the default sink (the ESI U22 XT when plugged in)
- The full binding list is in [`files/config/sxwmrc`](files/config/sxwmrc).

Audio:

- `audio-safe` - switch to the larger safe buffer (1024 frames).
- `audio-safe studio` - go back to the 512-frame default.
- `pw-top` - see PipeWire buffers and xruns.

Power:

- TLP starts charging at 75% and stops at 80% on BAT0 and BAT1. If the T440
  has only one battery, remove the two BAT1 lines from
  `/etc/tlp.d/50-t440.conf`.
- With the realtime kernel, battery life can be a little shorter. Check
  `uname -r` after reboot: it must end in `-rt-amd64`.

## Changing things later

The script and configs are normal files. Edit and re-run `--check`.

- Desktop keys/floats: edit `~/.config/sxwmrc`, press `Super+r`.
- Bar: edit `~/.config/sxbarc` (same file as `/usr/local/share/sxbarc`),
  then restart `sxbar`.
- Compositor: edit `~/.config/picom.conf`, then `pkill picom` and restart it
  (or log in again).
- Neko: edit `~/.config/neko/init.filo`.
- Wallpaper: put a new `.png` in `~/Pictures/Wallpapers/` and change `WALL`
  in `/usr/local/bin/sxwm-session`.
- st font/colours: edit `files/st/config.h`, copy it to
  `/usr/local/src/t440-setup/st/config.h`, then
  `make -C /usr/local/src/t440-setup/st && sudo make -C /usr/local/src/t440-setup/st install`.
- Audio buffer: edit `~/.config/rice/audio.env` (studio/safe values).
- Pinned program versions: change the `*_COMMIT` values at the top of
  `setup-t440.sh`.

## Re-running the script

The script is safe to run again: it backs up files, rewrites configs,
re-installs packages, and checks swap/GRUB without duplicating lines.
The GRUB kernel parameters are not duplicated (the script checks each word).

## Undo / recovery

- **Backups**: `/var/backups/setup-t440/<date>/` holds every replaced file
  with its full path (for example
  `/var/backups/setup-t440/<date>/etc/greetd/config.toml`).
- **Remove the swap file**: `sudo swapoff /swapfile && sudo rm /swapfile`,
  then remove the `/swapfile` line from `/etc/fstab`.
- **Normal kernel again**: at boot choose "Advanced options for Debian
  GNU/Linux" and the normal kernel. Or edit `/etc/default/grub` and set
  `GRUB_DEFAULT=0`, then `sudo update-grub`.
- **No automatic updates**: `sudo apt remove unattended-upgrades` (or set
  `APT::Periodic::Unattended-Upgrade "0";` in
  `/etc/apt/apt.conf.d/20auto-upgrades`).
- **No greetd**: `sudo systemctl disable greetd`, then `sudo systemctl start
  getty@tty1` (or reboot). Then `startx` uses `~/.xinitrc` -> `sxwm-session`.
- **Text rescue**: press `Ctrl+Alt+F2` for a text login, or add
  `init=/bin/sh` in the GRUB editor.

## About the "xt" menu

You wrote that some unixporn sxwm setups show a menu called **xt**. I could
not find any X11 menu program named `xt` in Debian 13 or in the sxwm
sources; web search was down at the time. The GitHub project `OlliV/xt` is a
terminal, not a menu. sxwm's own default launcher is **dmenu_run**.

So the menu here is **Debian dmenu** (`suckless-tools`) behind the small
wrapper `/usr/local/bin/t440-menu`, with Go Mono and the desktop colours.
To use another program later, change one line in `~/.config/sxwmrc`:

```
bind : mod + p : "t440-menu"
```

If you find the exact "xt" program, send me the link and I can add it.

## Debian 13 or Devuan?

Stay with **Debian 13**. The NixOS setup you had (greetd, TLP, thermald,
PipeWire, logind, systemd timers) is easiest on Debian. Devuan 6 exists
(released November 2025, supported to June 2030) and removes systemd, but
then logind, greetd integration, TLP power events and the user services for
PipeWire need extra work. This script is for Debian with systemd anyway.
Devuan is only worth it if you specifically want no systemd.

## Licences and sources

- **Plan 9 cursor theme** (`wintermute-cell/xcursor-plan9`): the repository
  has **no licence file**. The script clones it from GitHub at install time
  and does not redistribute the files here. Treat it as unlicensed and do
  not publish copies.
- **Neko** (`crgimenes/neko`): BSD-2-Clause.
- **sxwm** and **sxbar** (`uint23`): GPL-3.0.
- **st** (suckless): MIT/X11. `files/st/config.h` is derived from its
  `config.def.h`.
- **Go Mono** (`fonts-go`): Go font licence (BSD-style).
- **Debian packages**: their own licences.
- **Wallpapers** in `files/wallpapers/`: made for this setup (AI-generated
  art in Unix style), free to use.
- **NixOS T440 rice**: your own repository
  `github.com/pcpdarius22-jpg/nixos-t440-rice` - source for hardware, audio,
  power and tuning values.

Guides followed: the upstream READMEs (`sxwm`, `sxbar`, `st`, `xcursor-plan9`,
`neko`), Debian package pages for trixie, the xcursor-plan9 `default.nix`,
and the NixOS modules in your rice.

## What I verified and what I could not verify

Tested on **2026-12-31 and 2027-01-01** inside a real **Debian 13 (trixie)
amd64** root filesystem (the official Debian 13 container image), not on the
laptop. These things ran for real there: `apt-get` installed all packages
from the Debian mirrors; the script built `sxwm`, `sxbar` and `st` from the
pinned sources; it downloaded the Plan 9 cursor theme and Neko (SHA-256 OK);
it wrote every config file; it ran `update-grub`; it enabled and started the
services.

A chroot has no running systemd, no block devices and only one mapped user,
so a few **test-only helpers** (not in this project) were used inside it:

- a small `LD_PRELOAD` shim so `chown` to system users does not fail in the
  user namespace;
- fake T440 hardware data in `/sys` and `/proc/cpuinfo` (Intel GPU, Intel
  Wi-Fi, battery, SSD), so the Intel and SSD code paths ran;
- a `systemctl` wrapper that turns `enable`/`is-enabled`/`list-unit-files`
  into offline `systemctl --root=/` calls (the unit symlinks are real), a
  `sysctl` wrapper (a container cannot write `/proc/sys`), and a `swapon`
  wrapper that reports an 8 GiB swap partition;
- a `grub-probe` shim, so `grub-mkconfig` could write a real
  `/boot/grub/grub.cfg` with both kernels (normal and realtime).

Results on the script from **2027-01-01** (fresh Debian 13 root filesystem,
same test-only shims as above; the `systemctl` shim now also keeps a fake
active state for `--now` / `is-active`, and the `swapon` shim checks the real
`SWAPSPACE2` header written by `mkswap`):

- Install run: exit 0, "All checks passed." `pipewire-audio` 1.4.2-1 and
  `libspa-0.2-bluetooth` (Bluetooth audio) were installed from the Debian
  mirrors by real `apt-get`.
- Swap file `dd` fallback ran for real: the fake disk swap was 7 GiB, the
  `swapon` shim refused the `fallocate` file once, the script printed the
  warning and deleted it, then created a 1 GiB `/swapfile` with real `dd`
  and real `mkswap`. The shim accepted it only after it found the
  `SWAPSPACE2` header. The file is mode 600, size 1073741824, and
  `/etc/fstab` has one `/swapfile` line. `--check` then passed with 8 GiB.
- The active-service check found a real bug: the script enabled `zramswap`
  but did not start it, so `[FAIL] service active: zramswap` appeared.
  The script now runs `systemctl enable --now zramswap.service`. After that,
  the install run and the second run both pass with all checks OK.
- Second run: "Disk swap is already 8192 MiB: OK", "GRUB default is already
  the realtime kernel (menu index 1>0)", no duplicated lines, exit 0.
- `--check` after the install: exit 0. With the fake active state of `tlp`
  removed, it prints `[FAIL] service active: tlp` and exits 1. With
  `GRUB_DEFAULT="0"` forced by hand (earlier test), it fails on the GRUB
  check and exits 1.
- Package retry: a copy of the script with one extra bad package name was
  run with real `apt-get`. The full install failed, the script retried each
  package on its own, printed `These packages could not be installed:
  t440-no-such-package`, installed all other packages, and finished with
  exit 0 and all checks passed.
- Earlier results on commit `df85cf0` still stand: `--dry-run`, idempotent
  re-run, and the 7 swap state scenarios with a fake stateful `swapon`.
- `bash -n` and `shellcheck` 0.12.0 pass on `setup-t440.sh`; `sh -n` and
  `shellcheck -s sh` pass on the scripts in `files/system/`.
- System health additions on **2027-01-01** (same fresh chroot and shims,
  real `apt-get`): `unattended-upgrades`, `systemd-timesyncd`, `fwupd` and
  `smartmontools` installed from the Debian mirrors. Install run exit 0,
  "All checks passed." The run found that the Debian 13 smartmontools unit is
  `smartmontools.service`, not `smartd.service`; the script was fixed to use
  it. The GRUB hook was tested by setting `GRUB_DEFAULT="0"` and running
  `/etc/kernel/postinst.d/zzz-t440-rt-default`; it set `GRUB_DEFAULT="1>0"`
  again and `update-grub` ran. `--dry-run` exit 0; `--check` exit 0 with all
  new checks OK. `bash -n`, `sh -n` and `shellcheck` pass on the new scripts.
  The timers were enabled through the test-only `systemctl` shim; real timer
  firing and a real automatic update were not seen.
- Package names were checked on packages.debian.org for **trixie** (this
  found that `dmenu` is virtual, so the script uses `suckless-tools`).
  `dmenu_run`, greetd, tuigreet, fonts-go and picom were inspected; the
  sxbar build path `/usr/local/share/sxbarc` was read from its Makefile;
  the sxwm config was checked against `parser.c`.

Not verified (needs the laptop):

- The script was **not** run on the ThinkPad T440 itself, and it never
  partitions a disk (by design).
- A real boot with systemd as PID 1, the greetd/tuigreet login, the sxwm
  desktop, xclock position, Neko, picom, cursor theme, audio, suspend to
  RAM and the GRUB menu after reboot were **not** seen running.
- Real `update-grub` ran against a simulated disk (`/dev/sda1`); your disk
  and UEFI/BIOS setup may differ.
- The kernel `swapon` call on a new swap file was not exercised on a real
  kernel. In the chroot, real `fallocate`, `dd` and `mkswap` made the file,
  but a test shim stood in for `swapon` and the disk swap partition.

After the first reboot, run `sudo ./setup-t440.sh --check` and look at the
result.
