# goodix55b4-linux

> **Archived.** The PAM setup this repo automated has been proposed upstream in
> [TheWeirdDev/libfprint-goodix55b4-milan#11](https://github.com/TheWeirdDev/libfprint-goodix55b4-milan/pull/11).
> Use the driver project's README for installation; the scripts here remain
> readable as a reference (and still work as-is).

Fingerprint login, unlock and `sudo` for the **Goodix `27c6:55b4` / `27c6:5584`**
sensor on Linux — the one used in many Lenovo IdeaPad, ThinkBook, Yoga and
Legion laptops.

Stock `libfprint` has no driver for this sensor, so `fprintd` reports
*"No devices available"*. This repo is a **one-command installer and PAM
setup** around the existing community driver: it picks the right package for
your distribution, provisions the sensor, enrolls a finger, and — the part
most guides skip — wires fingerprint authentication into login, the lock
screen and `sudo`, with password fallback.

Tested on Arch Linux (Hyprland + SDDM). Prebuilt packages exist for Debian,
Ubuntu and Fedora.

## What this adds over the driver's README

The [driver project](https://github.com/TheWeirdDev/libfprint-goodix55b4-milan)
already documents manual installation, provisioning and troubleshooting.
This repo exists to automate that and to cover what it does not:

1. **PAM integration** — without it the driver works but `sudo`, SDDM and
   `hyprlock` still ask for a password. This is the main gap.
2. **One command** instead of selecting an asset, downloading, verifying,
   installing, provisioning and enrolling by hand.
3. **Provisioning dependencies per distribution**, not only Arch.
4. **Reversible** — `uninstall.sh` restores the distro libfprint and removes
   exactly the PAM line it added.

It does not contain a driver. The driver is TheWeirdDev's work; see
[Credits](#credits--license).

## Quick start

```bash
git clone https://github.com/ziuus/goodix55b4-linux.git
cd goodix55b4-linux
sudo ./install.sh
```

The installer will:

1. check that the `27c6:55b4` / `27c6:5584` sensor is present;
2. detect your distribution and install a matching prebuilt `libfprint`
   (or build the driver from source if there is no prebuilt);
3. make sure `fprintd` is installed and running;
4. add fingerprint authentication to PAM (password still works as fallback);
5. enroll `right-index-finger`, asking you to touch the sensor.

Then test it:

```bash
fprintd-verify -f right-index-finger
sudo -k && sudo true        # touch the sensor instead of typing a password
```

Dry run (no changes):

```bash
./install.sh --dry-run
```

Options:

```
--finger NAME     finger to enroll (default: right-index-finger)
--skip-driver     skip libfprint install (e.g. re-run after provisioning)
--no-enroll       skip enrollment
--no-pam          skip PAM integration
--build           force a source build
--dry-run         print the plan and exit
-y, --yes         no confirmation prompts
```

## "Sensor is not provisioned with the zero PSK"

This sensor ships paired with Windows. If you never used the reader under
Windows, or Windows is gone, the sensor still holds a random pairing key and
Linux cannot talk to it. `fprintd-enroll` then fails with:

```
Sensor is not provisioned with the zero PSK
```

Run the one-time provisioning step:

```bash
sudo ./provision.sh
```

It flashes firmware `GF3268_RTSEC_APP_10041` (if needed) and replaces the
Windows key with the zero PSK, using
[mpi3d/goodix-fp-dump](https://github.com/mpi3d/goodix-fp-dump).

> **Warning:** provisioning puts the sensor into firmware update mode and
> rewrites its firmware. It is the standard fix for this hardware and normally
> works, but a failed flash can leave the sensor unusable until it is reflashed.
> Do not suspend or unplug the machine while it runs. Read the upstream
> README first if you want to understand exactly what happens.

Afterwards re-run the installer without touching the driver:

```bash
sudo ./install.sh --skip-driver
```

## Enrolling more fingers

```bash
fprintd-enroll -f left-index-finger
fprintd-enroll -f right-thumb
fprintd-list "$USER"
fprintd-delete "$USER" -f right-index-finger
```

Finger names follow `fprintd`'s naming: `<left|right>-<thumb|index-finger|middle-finger|ring-finger|little-finger>`.

## What the PAM change does

`suspend`/`login` (and therefore `sudo`, `hyprlock`, SDDM, GDM, …) include the
system auth stack. The installer adds one line:

```
auth       sufficient                  pam_fprintd.so max-tries=2 timeout=15
```

- `sufficient` means a successful finger match authenticates immediately.
- A failed or missing finger falls through to the normal password prompt.
- `max-tries=2` and `timeout=15` keep the wait short; after that, type your
  password as usual.
- The file is backed up to `/etc/pam.d/system-auth.bak.<timestamp>`
  (`common-auth` on Debian/Ubuntu).

To get password-only back:

```bash
sudo ./uninstall.sh --keep-driver
```

## Uninstall

```bash
sudo ./uninstall.sh                 # PAM + restore distro libfprint
sudo ./uninstall.sh --keep-driver   # only remove the PAM line
sudo ./uninstall.sh --purge-prints  # also delete enrolled fingerprints
```

## How it works

- [TheWeirdDev/libfprint-goodix55b4-milan](https://github.com/TheWeirdDev/libfprint-goodix55b4-milan)
  is `libfprint` with the `goodix55b4` driver (Milan protocol/matcher). It is a
  drop-in replacement: same soname, same `fprintd` API, `provides`/`conflicts`
  `libfprint`.
- Prebuilt packages are attached to that project's GitHub releases for Arch,
  Debian 12/13, Ubuntu 24.04/26.04 and Fedora 43/44/45. The installer picks the
  right one and verifies it against `SHA256SUMS`.
- If your distro/architecture has no prebuilt, `install.sh --build` (or the
  automatic fallback) clones libfprint at the pinned commit
  `80a4b5e`, integrates the driver with `scripts/integrate.py`, and builds with
  meson. Build dependencies are installed per distribution family.
- Provisioning uses `goodix-fp-dump`, which speaks the sensor's firmware update
  protocol over USB.

Nothing proprietary is redistributed here: the installer downloads driver
packages from the upstream project and firmware from the upstream dump repo.

## Supported systems

| Distribution | Prebuilt | Source build |
|---|---|---|
| Arch / EndeavourOS / Manjaro / CachyOS | ✅ | ✅ |
| Debian 12, 13 | ✅ | ✅ |
| Ubuntu 24.04, 26.04 | ✅ | ✅ |
| Fedora 43, 44, 45 | ✅ | ✅ |
| openSUSE Tumbleweed/Leap | – | ✅ |
| Other x86_64 distros | – | ✅ (needs meson/ninja) |

Arch users can also use the AUR package directly:
`libfprint-goodix55b4`.

## Troubleshooting

**`No devices available` from fprintd**
The patched libfprint is not installed, or a distro update replaced it.
Re-run `sudo ./install.sh --skip-driver --no-enroll --no-pam` (or the full
installer).

**`verify-no-match`**
Usually a bad enrollment. Delete and enroll again:

```bash
fprintd-delete "$USER" -f right-index-finger
fprintd-enroll -f right-index-finger
```

Enroll the same finger twice if recognition is unreliable — `fprintd` allows
multiple prints per finger name.

**Sensor not detected at all**
Check `lsusb | grep -i goodix` (expect `27c6:55b4`). If it is missing, the
reader may be disabled in the BIOS/UEFI, or your model uses a different
controller. `install.sh` refuses to continue when the USB ID is absent.

**`fprintd` is not running**
`sudo systemctl enable --now fprintd`, then `fprintd-list "$USER"`.

**Locked out after a bad PAM edit**
Boot a TTY/root shell, restore the backup:

```bash
sudo cp /etc/pam.d/system-auth.bak.<timestamp> /etc/pam.d/system-auth
```

or delete the single `pam_fprintd.so` line. `sufficient` never blocks the
password path, so this should not happen with this installer.

## Credits & license

- Driver and prebuilt packages:
  [TheWeirdDev/libfprint-goodix55b4-milan](https://github.com/TheWeirdDev/libfprint-goodix55b4-milan)
  (LGPL-2.1-or-later), built on [libfprint](https://gitlab.freedesktop.org/libfprint/libfprint)
  (LGPL-2.1-or-later).
- Provisioning tool and firmware:
  [mpi3d/goodix-fp-dump](https://github.com/mpi3d/goodix-fp-dump) (MIT).
- This installer: MIT, see [LICENSE](LICENSE).

Not affiliated with Goodix, Lenovo, or the upstream projects. Use at your own
risk; flashing firmware is never completely risk-free.
