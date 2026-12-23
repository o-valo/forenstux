# ForensTux

<img src="ForensTux.jpg" alt="ForensTux" width="640">

**Deutsch:** [README.ger.md](README.ger.md) · **English:** [README.md](README.md)

A headless forensic live ISO. It boots on UEFI and Legacy BIOS, presents
attached disks read-only, and lets a network agent inspect them and image them
with `ddrescue` — without a desktop, without `snapd`, without `cloud-init`.

Built on Ubuntu 24.04 LTS (`noble`, amd64) with `debootstrap --variant=minbase`.

**Beta 0.5.0-beta:** This is still a beta.

Background article and test report (German):
- [ForensTux: ein Live-ISO für die Datenträger-Prüfung](https://zwischenmenschmaschinlich.de/beitraege/forenstux-ein-live-iso-fuer-die-datentraeger-pruefung.html)
- [ForensTux 0.5.0-beta: Prüfstand und Testbericht](https://zwischenmenschmaschinlich.de/beitraege/forenstux-0-5-0-beta-pruefstand-und-testbericht.html)

## What it does

- **Read-only by rule:** a udev rule (`99-forensic-ro.rules`) sets attached
  disks read-only at block level (`blockdev --setro`) when they appear, without
  mounting them automatically. One disk can be exempted by its `ID_SERIAL`
  (`RESCUE_DISK_SERIAL`).
- **Two accounts:**
  - A start user with a password and `sudo`; the user name is chosen in the
    config.
  - `forensic-agent`: key-only login, no shell. An SSH `command=` wrapper
    (`/usr/local/bin/forensic-agent-wrapper.py`) accepts exactly four commands
    and answers in JSON:
    - `lsblk`
    - `smart /dev/sdX` (or `/dev/nvmeXnY`)
    - `rescue-start /dev/sdX <job-id>`
    - `rescue-status <job-id>`
  - Anything else is rejected with a JSON error. `forensic-agent` may run only
    `smartctl`, `ddrescue` and `systemd-run` with `sudo`.
- **Imaging:** `rescue-start` launches `ddrescue` in the background as its own
  systemd unit; `rescue-status` reads state and map file. `ddrescue` writes
  images and map files to `/srv/forensic-images`. The wrapper refuses a RAM
  tmpfs or overlay there: mount an sshfs/NFS target first, or exempt a target
  disk with `RESCUE_DISK_SERIAL`.
  The live system ships `~/destination-mount.sh` in the start user's home: it
  lists attached disks with `ID_SERIAL` and a `dmesg` excerpt, makes the chosen
  disk writable (`blockdev --setrw`) and mounts its first data partition at
  `/srv/forensic-images`. Run `~/destination-mount.sh` (interactive),
  `~/destination-mount.sh /dev/sdb`, or `~/destination-mount.sh --status`. Put
  the printed `RESCUE_DISK_SERIAL="…"` line into `forenstux.conf` so the disk
  stays writable after the next boot.
- **Network:** `systemd-networkd` with DHCP or a static address. Optional WLAN
  (SSID and password from the config) and WireGuard (drop in a finished
  `wg0.conf`, or point `WG_CONF_FILE` at it).
- **Tools:** `smartctl`, `ddrescue`, `nvme-cli`, `parted`, `rsync`, `ntfs-3g`,
  `ssh`, `sshfs`, `tmux`, `screen`, `htop`, `nano` (also callable as `pico`),
  `ping`, `curl`, `wget`, `lynx`, `less`.
- **Self-checking build:** at the end the build verifies users, the sudo rule,
  SSH password login, network files, WLAN file, WireGuard file and service,
  and that all tools are in the SquashFS.

## Requirements

Ubuntu or Debian host, root privileges, and:

```bash
sudo apt-get install debootstrap squashfs-tools xorriso grub-pc-bin grub-efi-amd64-bin mtools
```

## Build

1. Copy `forenstux.example.conf` to `forenstux.conf` (mode `0600`). Fill in at
   least `AGENT_PUBKEY` and `ADMIN_PASSWORD`.
2. Optional: put a `wg0.conf` next to the script. It is checked for
   `[Interface]`, `PrivateKey` and `Address`, then copied to
   `/etc/wireguard/wg0.conf` and `wg-quick@wg0` is enabled.
3. Run:

```bash
sudo bash build-forenstux-iso.sh
```

> **Note:** A finished ISO contains the embedded `wg0.conf` and, if set, the
> WLAN credentials from `forenstux.conf` – never share or publish such images.

The result is `ubuntu-mini-forenstux-24.04.iso` next to the script. A build
takes about 6–11 minutes and needs network access to `archive.ubuntu.com`.
Another config file:

```bash
sudo env FORENSTUX_CONFIG=/path/to/forenstux.conf bash build-forenstux-iso.sh
```

## Configuration (`forenstux.conf`)

Every variable can also be given in the environment; the environment wins.

| Variable | Meaning |
|---|---|
| `AGENT_PUBKEY` | **Required.** SSH public key for `forensic-agent`. |
| `ADMIN_USER` | Name of the start user (`[a-z_][a-z0-9_-]`, max. 32 chars). Default if empty: `admin`. |
| `ADMIN_PASSWORD` | Password for the start user in clear text; hashed during the build. A placeholder (`CHANGE_ME`) aborts the build. |
| `ADMIN_PASSWORD_HASH` | Alternative: a finished hash (e.g. `mkpasswd -m sha-512`). Leave `ADMIN_PASSWORD` empty then. |
| `ADMIN_PUBKEY` | Optional extra SSH public key for the start user. |
| `NET_MODE` | `dhcp` (default) or `static`. |
| `STATIC_IP`, `STATIC_PREFIX`, `STATIC_GATEWAY`, `DNS_SERVERS` | Used with `NET_MODE=static`. |
| `WIFI_SSID`, `WIFI_PASSWORD` | Optional WLAN. Empty SSID = no WLAN. |
| `WIFI_INTERFACE`, `WIFI_COUNTRY`, `WIFI_HIDDEN` | Defaults `wlan0`, `DE`, `no`. |
| `WG_CONF_FILE` | Path to the WireGuard config. Empty = `<script dir>/wg0.conf`. Missing file = WireGuard off. |
| `MIRROR` | Ubuntu mirror, default `http://archive.ubuntu.com/ubuntu`. |
| `RESCUE_DISK_SERIAL` | Optional: `ID_SERIAL` of a target disk that stays writable (exempt in the udev rule). |
| `WORKDIR` | Working directory, default `<script dir>/build`. |

## Use after boot

Log in as the start user from `ADMIN_USER`:

```bash
ssh <user>@<guest-ip>
sudo -i
```

Talk to the agent with its key:

```bash
ssh -i agent_key forensic-agent@<guest-ip> "lsblk"
ssh -i agent_key forensic-agent@<guest-ip> "smart /dev/sda"
ssh -i agent_key forensic-agent@<guest-ip> "rescue-start /dev/sdb job-1"
ssh -i agent_key forensic-agent@<guest-ip> "rescue-status job-1"
```

If WireGuard is configured, `wg-quick@wg0` starts at boot. Check with
`sudo wg show`. To test WireGuard in a running live system without rebuilding:

```bash
sudo install -m 600 wg0.conf /etc/wireguard/wg0.conf
sudo systemctl start wg-quick@wg0
```

## Security notes

- `forensic-agent` has no shell. The wrapper checks the command against a
  whitelist and validates paths and job IDs.
- Root SSH login is disabled. SSH password login is enabled for the start
  user only; `AllowUsers` lists `forensic-agent` and the start user.
- `forenstux.conf` and `wg0.conf` contain secrets. Keep them at mode `0600` and
  out of version control.

## License

Copyright (C) 2026 Olav Surawski (o-valo).

AGPL-3.0-or-later — see [LICENSE](LICENSE). Powered by AI

This project was developed with the support of AI-assisted tools for the code changes and the documentation. The code, the tests and the architecture decisions come from a human being who is responsible for them; remaining defects are the responsibility of the project.

The models used are not named. The tools used have no influence on the licence: the project remains under AGPL-3.0-or-later (see LICENSE).
