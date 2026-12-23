# ForensTux

<img src="ForensTux.jpg" alt="ForensTux" width="640">

**Deutsch:** [README.ger.md](README.ger.md) · **English:** [README.md](README.md)

Ein headless Forensik-Live-ISO. Es bootet unter UEFI und Legacy BIOS, stellt
angeschlossene Datenträger rein lesend bereit und lässt einen Netzwerk-Agenten
sie prüfen und mit `ddrescue` sichern — ohne Desktop, ohne `snapd`, ohne
`cloud-init`.

Basis ist Ubuntu 24.04 LTS (`noble`, amd64), gebaut mit
`debootstrap --variant=minbase`.

**Beta 0.5.0-beta:** Das ist noch eine Beta.

Hintergrundartikel und Testbericht:
- [ForensTux: ein Live-ISO für die Datenträger-Prüfung](https://zwischenmenschmaschinlich.de/beitraege/forenstux-ein-live-iso-fuer-die-datentraeger-pruefung.html)
- [ForensTux 0.5.0-beta: Prüfstand und Testbericht](https://zwischenmenschmaschinlich.de/beitraege/forenstux-0-5-0-beta-pruefstand-und-testbericht.html)

## Was es kann

- **Rein lesend:** Eine udev-Regel (`99-forensic-ro.rules`) setzt angeschlossene
  Datenträger beim Hinzufügen auf Block-Ebene schreibgeschützt
  (`blockdev --setro`), ohne sie automatisch einzuhängen. Eine Zielplatte kann
  per `ID_SERIAL` (`RESCUE_DISK_SERIAL`) ausgenommen werden.
- **Zwei Zugänge:**
  - Ein Startbenutzer mit Passwort und `sudo`; der Name kommt aus der Konfiguration.
  - `forensic-agent`: nur SSH-Schlüssel, keine Shell. Ein Wrapper
    (`/usr/local/bin/forensic-agent-wrapper.py`) erlaubt genau vier Befehle und
    antwortet in JSON:
    - `lsblk`
    - `smart /dev/sdX` (oder `/dev/nvmeXnY`)
    - `rescue-start /dev/sdX <job-id>`
    - `rescue-status <job-id>`
  - Alles andere wird mit einer JSON-Fehlermeldung abgelehnt. `forensic-agent`
    darf per `sudo` nur `smartctl`, `ddrescue` und `systemd-run` starten.
- **Sicherung:** `rescue-start` startet `ddrescue` im Hintergrund als eigene
  systemd-Unit; `rescue-status` liest Zustand und Map-Datei. `ddrescue` schreibt
  Rettungsbilder und Map-Dateien nach `/srv/forensic-images`. Der Wrapper lehnt
  ab, wenn dieser Ordner auf einem RAM-tmpfs oder Overlay liegt: vorher ein
  sshfs/NFS-Ziel einhängen oder eine Zielplatte per `RESCUE_DISK_SERIAL`
  ausnehmen. Das Live-System legt `~/destination-mount.sh` ins Home des
  Startbenutzers: es listet angeschlossene Platten mit `ID_SERIAL` und einem
  `dmesg`-Auszug, stellt die gewählte Platte beschreibbar (`blockdev --setrw`)
  und hängt ihre erste Datenpartition nach `/srv/forensic-images` ein. Aufruf:
  `~/destination-mount.sh` (Menü), `~/destination-mount.sh /dev/sdb` oder
  `~/destination-mount.sh --status`. Die ausgegebene Zeile
  `RESCUE_DISK_SERIAL="…"` in `forenstux.conf` übernehmen, damit die Platte beim
  nächsten Start beschreibbar bleibt.
- **Netzwerk:** `systemd-networkd` mit DHCP oder fester Adresse. Optional WLAN
  (SSID und Passwort aus der Konfiguration) und WireGuard (fertige `wg0.conf`
  ablegen oder per `WG_CONF_FILE` darauf zeigen).
- **Werkzeuge:** `smartctl`, `ddrescue`, `nvme-cli`, `parted`, `rsync`,
  `ntfs-3g`, `ssh`, `sshfs`, `tmux`, `screen`, `htop`, `nano` (auch als
  `pico`), `ping`, `curl`, `wget`, `lynx`, `less`.
- **Selbstprüfung beim Bau:** Am Ende prüft der Bau Benutzer, sudo-Regel,
  SSH-Passwortanmeldung, Netzwerkdateien, WLAN-Datei, WireGuard-Datei und
  -Dienst und ob alle Werkzeuge im SquashFS liegen.

## Voraussetzungen

Ubuntu- oder Debian-Host, root-Rechte und:

```bash
sudo apt-get install debootstrap squashfs-tools xorriso grub-pc-bin grub-efi-amd64-bin mtools
```

## Bauen

1. `forenstux.example.conf` nach `forenstux.conf` kopieren (Rechte `0600`).
   Mindestens `AGENT_PUBKEY` und `ADMIN_PASSWORD` ausfüllen.
2. Optional: eine `wg0.conf` neben das Skript legen. Sie wird auf `[Interface]`,
   `PrivateKey` und `Address` geprüft, nach `/etc/wireguard/wg0.conf` kopiert
   und `wg-quick@wg0` aktiviert.
3. Starten:

```bash
sudo bash build-forenstux-iso.sh
```

> **Hinweis:** Fertig gebaute ISOs enthalten die eingebettete `wg0.conf` und ggf.
> WLAN-Zugangsdaten aus `forenstux.conf` – solche Images niemals öffentlich
> teilen oder weitergeben.

Das Ergebnis ist `ubuntu-mini-forenstux-24.04.iso` neben dem Skript. Ein Bau
dauert etwa 6–11 Minuten und braucht Netzzugang zu `archive.ubuntu.com`. Andere
Konfigurationsdatei:

```bash
sudo env FORENSTUX_CONFIG=/pfad/zu/forenstux.conf bash build-forenstux-iso.sh
```

## Konfiguration (`forenstux.conf`)

Jede Variable kann auch in der Umgebung stehen; die Umgebung gewinnt.

| Variable | Bedeutung |
|---|---|
| `AGENT_PUBKEY` | **Pflicht.** Öffentlicher SSH-Schlüssel für `forensic-agent`. |
| `ADMIN_USER` | Name des Startbenutzers (`[a-z_][a-z0-9_-]`, max. 32 Zeichen). Leer = `admin`. |
| `ADMIN_PASSWORD` | Passwort des Startbenutzers im Klartext; wird beim Bauen gehasht. Ein Platzhalter (`CHANGE_ME`) bricht den Bau ab. |
| `ADMIN_PASSWORD_HASH` | Alternativ ein fertiger Hash (z. B. `mkpasswd -m sha-512`). Dann `ADMIN_PASSWORD` leer lassen. |
| `ADMIN_PUBKEY` | Optional: zusätzlicher SSH-Schlüssel für den Startbenutzer. |
| `NET_MODE` | `dhcp` (Standard) oder `static`. |
| `STATIC_IP`, `STATIC_PREFIX`, `STATIC_GATEWAY`, `DNS_SERVERS` | Gelten bei `NET_MODE=static`. |
| `WIFI_SSID`, `WIFI_PASSWORD` | Optionales WLAN. Leere SSID = kein WLAN. |
| `WIFI_INTERFACE`, `WIFI_COUNTRY`, `WIFI_HIDDEN` | Standard `wlan0`, `DE`, `no`. |
| `WG_CONF_FILE` | Pfad zur WireGuard-Konfiguration. Leer = `<Skriptordner>/wg0.conf`. Fehlt die Datei, bleibt WireGuard aus. |
| `MIRROR` | Ubuntu-Mirror, Standard `http://archive.ubuntu.com/ubuntu`. |
| `RESCUE_DISK_SERIAL` | Optional: `ID_SERIAL` einer Zielplatte, die beschreibbar bleibt (Ausnahme in der udev-Regel). |
| `WORKDIR` | Arbeitsordner, Standard `<Skriptordner>/build`. |

## Bedienung nach dem Start

Anmelden als Startbenutzer aus `ADMIN_USER`:

```bash
ssh <benutzer>@<Gast-IP>
sudo -i
```

Den Agenten mit seinem Schlüssel ansprechen:

```bash
ssh -i agent_key forensic-agent@<Gast-IP> "lsblk"
ssh -i agent_key forensic-agent@<Gast-IP> "smart /dev/sda"
ssh -i agent_key forensic-agent@<Gast-IP> "rescue-start /dev/sdb job-1"
ssh -i agent_key forensic-agent@<Gast-IP> "rescue-status job-1"
```

Ist WireGuard konfiguriert, startet `wg-quick@wg0` beim Boot. Prüfen mit
`sudo wg show`. WireGuard in einem laufenden Live-System ohne Neubau testen:

```bash
sudo install -m 600 wg0.conf /etc/wireguard/wg0.conf
sudo systemctl start wg-quick@wg0
```

## Sicherheit

- `forensic-agent` hat keine Shell. Der Wrapper prüft Befehle gegen eine
  Whitelist und validiert Pfade und Job-IDs.
- Root-Anmeldung per SSH ist gesperrt. Passwort-Anmeldung per SSH gilt nur für
  den Startbenutzer; `AllowUsers` nennt `forensic-agent` und den Startbenutzer.
- `forenstux.conf` und `wg0.conf` enthalten Geheimnisse. Rechte `0600` halten
  und nicht in die Versionsverwaltung aufnehmen.

## Lizenz

Copyright (C) 2026 Olav Surawski (o-valo).

AGPL-3.0-or-later — siehe [LICENSE](LICENSE). Mit KI-Unterstützung erstellt

Dieses Projekt entstand mit Unterstützung KI-gestützter Werkzeuge bei Codeänderungen und Dokumentation. Der Code, die Tests und die Architekturentscheidungen stammen von einer Person, die dafür verantwortlich ist; verbleibende Fehler liegen in der Verantwortung des Projekts.

Die eingesetzten Modelle werden nicht genannt. Die Werkzeuge haben keinen Einfluss auf die Lizenz: Das Projekt bleibt unter AGPL-3.0-or-later (siehe LICENSE).
