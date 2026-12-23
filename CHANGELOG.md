# Changelog

## 0.5.0-beta — 2026-12-23

First public beta. ForensTux is not 1.0.0 yet: UEFI and Legacy BIOS boot,
`NET_MODE=static` and a real WLAN in a guest are still untested.

- Headless Ubuntu 24.04 (`noble`, amd64) live ISO on `debootstrap
  --variant=minbase`, built for UEFI and Legacy BIOS.
- Read-only by rule: udev rule `99-forensic-ro.rules` sets attached disks
  read-only. A target disk listed in `RESCUE_DISK_SERIAL` (its `ID_SERIAL`)
  is exempt from that rule.
- `forensic-agent`: key-only SSH login, no shell. Wrapper whitelist: `lsblk`,
  `smart`,   `rescue-start`, `rescue-status`; answers in JSON. Sudo only for
  `smartctl`, `ddrescue` and `systemd-run`. Images and map files go to
  `/srv/forensic-images`. `rescue-start` refuses a RAM tmpfs or overlay target
  and runs `ddrescue` in the background as its own systemd unit; `rescue-status`
  reports the unit state and the map file.
- Target disk helper `~/destination-mount.sh` in the start user's home: lists
  attached disks with `ID_SERIAL` and a `dmesg` excerpt, makes the chosen disk
  writable (`blockdev --setrw`), mounts its first data partition at
  `/srv/forensic-images` and prints the `RESCUE_DISK_SERIAL` line for the config.

- Start user from the config (`ADMIN_USER`, `ADMIN_PASSWORD` or
  `ADMIN_PASSWORD_HASH`, optional `ADMIN_PUBKEY`) with password login and
  `sudo` (`/etc/sudoers.d/forenstux-sudo`).
- Network: `systemd-networkd` with DHCP or static address. Optional WLAN
  (`WIFI_*`) and optional WireGuard (`wg0.conf` or `WG_CONF_FILE`).
- Tools: `smartctl`, `ddrescue`, `nvme-cli`, `parted`, `rsync`, `ntfs-3g`,
  `ssh`, `sshfs`, `tmux`, `screen`, `htop`, `nano`/`pico`, `ping`, `curl`,
  `wget`, `lynx`, `less`.
- Self-checking build script: checks users, sudo rule, SSH password login,
  network and WLAN files, WireGuard file and service, the wrapper, the udev
  rule, `destination-mount.sh` and all tools in the SquashFS.
- Config file `forenstux.conf` (template `forenstux.example.conf`, mode
  `0600`). The environment overrides the file; `FORENSTUX_CONFIG` points to
  another config.
