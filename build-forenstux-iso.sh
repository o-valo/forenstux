#!/bin/bash
# =============================================================================
# build-forenstux-iso.sh — Ubuntu Mini ForensTux
# Version: 0.5.0-beta
#
# Baut unter Ubuntu/Debian eine bootfähige, headless Live-ISO
# (ubuntu-mini-forenstux-24.04.iso, UEFI + Legacy BIOS).
# Die ISO dient ausschließlich zur rein lesenden Analyse angeschlagener
# Datenträger über einen Netzwerk-Agenten (SSH ForcedCommand) und zur
# Sicherung mit ddrescue.
#
# AUFRUF ZUM BAUEN (als root, weil debootstrap/chroot Rechte brauchen):
#
#   ./build-forenstux-iso.sh
#
#   Einstellungen stehen in forenstux.conf neben diesem Skript (Vorlage).
#   Jede Variable kann auch per Umgebung gesetzt werden; Umgebung gewinnt.
#   Alternativer Pfad: FORENSTUX_CONFIG=/pfad/forenstux.conf
#
#   Variablen (forenstux.conf oder Umgebung):
#     AGENT_PUBKEY         SSH-Pubkey für den User forensic-agent (Pflicht)
#     ADMIN_USER           Startbenutzer mit sudo (Standard: admin)
#     ADMIN_PASSWORD       Passwort des Startbenutzers (Klartext, wird gehasht)
#     ADMIN_PASSWORD_HASH  alternativ: fertiger Passwort-Hash (mkpasswd -m sha-512)
#     ADMIN_PUBKEY         optional: SSH-Pubkey für den Startbenutzer
#     NET_MODE             dhcp (Standard) oder static
#     STATIC_IP, STATIC_PREFIX (Standard 24), STATIC_GATEWAY, DNS_SERVERS
#     WIFI_SSID, WIFI_PASSWORD, WIFI_INTERFACE (wlan0), WIFI_COUNTRY (DE),
#     WIFI_HIDDEN (no)    optionales WLAN; leer = kein WLAN
#     WG_CONF_FILE         Pfad zu einer wg0.conf (Standard: <Skriptordner>/wg0.conf);
#                           existiert die Datei, wird sie als /etc/wireguard/wg0.conf
#                           eingebaut und wg-quick@wg0 aktiviert
#     RESCUE_DISK_SERIAL   optional: ID_SERIAL einer Zielplatte, die NICHT
#                           schreibgeschützt wird (Ausnahme in 99-forensic-ro.rules)
#     MIRROR               Ubuntu-Mirror (Standard: http://archive.ubuntu.com/ubuntu)
#     WORKDIR              Arbeitsordner (Standard: <Skriptordner>/build)
#
# TEST-BOOT IN QEMU (UEFI):
#
#   qemu-system-x86_64 -m 2048 -enable-kvm -cpu host \
#     -bios /usr/share/OVMF/OVMF_CODE.fd \
#     -cdrom ubuntu-mini-forenstux-24.04.iso \
#     -netdev user,id=n0,hostfwd=tcp:127.0.0.1:2222-:22 -device virtio-net-pci,netdev=n0
#
#   Legacy BIOS: einfach -bios ... weglassen.
#   SSH-Agent-Probe (auf dem Host, Key des Agenten):
#     ssh -i agent_key -p 2222 forensic-agent@127.0.0.1 "lsblk"
#     ssh -i agent_key -p 2222 forensic-agent@127.0.0.1 "smart /dev/sda"
#
# Ende: #EOF
# =============================================================================
set -euo pipefail

VERSION="0.5.0-beta"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

log() { printf '\n[%s] %s\n' "$(date +%H:%M:%S)" "$*"; }
die() { printf 'FEHLER: %s\n' "$*" >&2; exit 1; }
wpa_escape() { local s="$1"; s="${s//\\/\\\\}"; s="${s//\"/\\\"}"; printf '%s' "$s"; }

# --- Konfiguration einlesen (forenstux.conf; Umgebung gewinnt) ----------------
FORENSTUX_CONFIG="${FORENSTUX_CONFIG:-$SCRIPT_DIR/forenstux.conf}"
_CFG_VARS="AGENT_PUBKEY ADMIN_PUBKEY ADMIN_USER ADMIN_PASSWORD ADMIN_PASSWORD_HASH NET_MODE STATIC_IP STATIC_PREFIX STATIC_GATEWAY DNS_SERVERS WIFI_SSID WIFI_PASSWORD WIFI_INTERFACE WIFI_COUNTRY WIFI_HIDDEN WG_CONF_FILE RESCUE_DISK_SERIAL MIRROR WORKDIR"
declare -A _ENV_VOR=()
for _v in $_CFG_VARS; do
  if [ -n "${!_v:-}" ]; then _ENV_VOR["$_v"]="${!_v}"; fi
done
if [ -f "$FORENSTUX_CONFIG" ]; then
  # shellcheck disable=SC1090
  . "$FORENSTUX_CONFIG"
else
  log "Konfiguration $FORENSTUX_CONFIG fehlt, nutze Umgebung/Standardwerte"
fi
for _v in "${!_ENV_VOR[@]}"; do printf -v "$_v" '%s' "${_ENV_VOR[$_v]}"; done
unset _v _ENV_VOR

[ "$(id -u)" -eq 0 ] || die "Bitte als root ausführen (sudo)."
[ -d "$SCRIPT_DIR" ] || die "Skriptordner fehlt."

WORKDIR="${WORKDIR:-$SCRIPT_DIR/build}"
ROOTFS="$WORKDIR/rootfs"
ISODIR="$WORKDIR/iso"
OUTISO="$SCRIPT_DIR/ubuntu-mini-forenstux-24.04.iso"
MIRROR="${MIRROR:-http://archive.ubuntu.com/ubuntu}"
SUITE="noble"
ARCH="amd64"
AGENT_PUBKEY="${AGENT_PUBKEY:-PLACEHOLDER_REPLACE_WITH_AGENT_PUBKEY}"
ADMIN_PUBKEY="${ADMIN_PUBKEY:-}"
ADMIN_USER="${ADMIN_USER:-admin}"
ADMIN_PASSWORD="${ADMIN_PASSWORD:-}"
ADMIN_PASSWORD_HASH="${ADMIN_PASSWORD_HASH:-}"
NET_MODE="${NET_MODE:-dhcp}"
STATIC_IP="${STATIC_IP:-}"
STATIC_PREFIX="${STATIC_PREFIX:-24}"
STATIC_GATEWAY="${STATIC_GATEWAY:-}"
DNS_SERVERS="${DNS_SERVERS:-}"
DNS_SERVERS="${DNS_SERVERS//,/ }"
WIFI_SSID="${WIFI_SSID:-}"
WIFI_PASSWORD="${WIFI_PASSWORD:-}"
WIFI_INTERFACE="${WIFI_INTERFACE:-wlan0}"
WIFI_COUNTRY="${WIFI_COUNTRY:-DE}"
WIFI_HIDDEN="${WIFI_HIDDEN:-no}"
WG_CONF_FILE="${WG_CONF_FILE:-$SCRIPT_DIR/wg0.conf}"
RESCUE_DISK_SERIAL="${RESCUE_DISK_SERIAL:-}"

# --- Konfiguration prüfen ----------------------------------------------------
[[ "$ADMIN_USER" =~ ^[a-z_][a-z0-9_-]{0,31}$ ]] || die "ADMIN_USER ungültig: $ADMIN_USER"
if [ -n "$RESCUE_DISK_SERIAL" ]; then
  [[ "$RESCUE_DISK_SERIAL" =~ ^[A-Za-z0-9_.:-]{1,80}$ ]] || die "RESCUE_DISK_SERIAL ungültig (nur Buchstaben, Ziffern, _ . : -)."
fi
if [ -z "$ADMIN_PASSWORD" ] && [ -z "$ADMIN_PASSWORD_HASH" ]; then
  die "ADMIN_PASSWORD (oder ADMIN_PASSWORD_HASH) fehlt — Zugang per Passwort nicht möglich."
fi
case "$ADMIN_PASSWORD" in CHANGE_ME|bitte-aendern) die "ADMIN_PASSWORD in $FORENSTUX_CONFIG ist noch der Platzhalter." ;; esac
case "$NET_MODE" in
  dhcp) ;;
  static)
    [ -n "$STATIC_IP" ] || die "NET_MODE=static braucht STATIC_IP."
    [ -n "$STATIC_GATEWAY" ] || die "NET_MODE=static braucht STATIC_GATEWAY."
    [[ "$STATIC_PREFIX" =~ ^[0-9]{1,2}$ ]] || die "STATIC_PREFIX ungültig: $STATIC_PREFIX"
    ;;
  *) die "NET_MODE muss dhcp oder static sein (ist: $NET_MODE)." ;;
esac
if [ -n "$WIFI_SSID" ]; then
  [[ "$WIFI_INTERFACE" =~ ^[A-Za-z0-9_.-]{1,15}$ ]] || die "WIFI_INTERFACE ungültig: $WIFI_INTERFACE"
  [[ "$WIFI_COUNTRY" =~ ^[A-Z]{2}$ ]] || die "WIFI_COUNTRY muss ein 2-Buchstaben-Code sein (z.B. DE)."
  case "$WIFI_HIDDEN" in yes|no) ;; *) die "WIFI_HIDDEN muss yes oder no sein." ;; esac
fi
WG_AN=0
if [ -f "$WG_CONF_FILE" ]; then
  WG_AN=1
  grep -q '^[[:space:]]*\[Interface\]' "$WG_CONF_FILE" || die "WireGuard: [Interface] fehlt in $WG_CONF_FILE."
  grep -q '^[[:space:]]*PrivateKey[[:space:]]*=' "$WG_CONF_FILE" || die "WireGuard: PrivateKey fehlt in $WG_CONF_FILE."
  grep -q '^[[:space:]]*Address[[:space:]]*=' "$WG_CONF_FILE" || die "WireGuard: Address fehlt in $WG_CONF_FILE."
  log "WireGuard: $WG_CONF_FILE wird als /etc/wireguard/wg0.conf eingebaut"
fi
if [ "$AGENT_PUBKEY" = "PLACEHOLDER_REPLACE_WITH_AGENT_PUBKEY" ]; then
  log "WARNUNG: AGENT_PUBKEY ist noch der Platzhalter."
fi
log "Konfiguration: Benutzer=$ADMIN_USER, Netz=$NET_MODE, WLAN=${WIFI_SSID:-aus}, WireGuard=$([ "$WG_AN" = "1" ] && echo "an ($WG_CONF_FILE)" || echo aus)"
for tool in debootstrap mksquashfs xorriso grub-mkrescue unsquashfs; do
  command -v "$tool" >/dev/null 2>&1 || die "Werkzeug fehlt: $tool (apt-get install debootstrap squashfs-tools xorriso grub-pc-bin grub-efi-amd64-bin mtools)"
done

# --- Aufräum-Falle: Chroot-Mounts immer lösen --------------------------------
CHROOT_MOUNTED=0
cleanup() {
  set +e
  if [ "$CHROOT_MOUNTED" = "1" ]; then
    for d in dev/pts dev proc sys; do
      if mountpoint -q "$ROOTFS/$d" 2>/dev/null; then
        umount -l "$ROOTFS/$d" 2>/dev/null || umount "$ROOTFS/$d" 2>/dev/null
      fi
    done
  fi
}
trap cleanup EXIT

mount_chroot() {
  mount -t proc proc "$ROOTFS/proc"
  mount -t sysfs sysfs "$ROOTFS/sys"
  mount --bind /dev "$ROOTFS/dev"
  mount -t devpts devpts "$ROOTFS/dev/pts" 2>/dev/null || true
  CHROOT_MOUNTED=1
}

chroot_run() { chroot "$ROOTFS" /usr/bin/env -i PATH=/usr/sbin:/usr/bin:/sbin:/bin DEBIAN_FRONTEND=noninteractive HOME=/root TERM=xterm "$@"; }

# =============================================================================
log "Ubuntu Mini ForensTux $VERSION — Bau startet"
rm -rf "$WORKDIR"
mkdir -p "$ROOTFS" "$ISODIR/live" "$ISODIR/boot/grub"

# --- 1. Basissystem mit debootstrap ------------------------------------------
log "1/10 debootstrap $SUITE ($ARCH, minbase) nach $ROOTFS"
EXTRA_OPTS=""
[ -f /usr/share/keyrings/ubuntu-archive-keyring.gpg ] || EXTRA_OPTS="--no-check-gpg"
debootstrap --arch="$ARCH" --variant=minbase --components=main,universe \
  $EXTRA_OPTS "$SUITE" "$ROOTFS" "$MIRROR"

# --- 2. Chroot vorbereiten ----------------------------------------------------
log "2/10 Chroot vorbereiten (sources.list, policy-rc.d)"
cat > "$ROOTFS/etc/apt/sources.list" <<EOF
deb $MIRROR $SUITE main universe
deb $MIRROR $SUITE-updates main universe
deb $MIRROR $SUITE-security main universe
EOF

# Dienste starten während des Baus nicht
cat > "$ROOTFS/usr/sbin/policy-rc.d" <<'EOF'
#!/bin/sh
exit 101
EOF
chmod 0755 "$ROOTFS/usr/sbin/policy-rc.d"

mount_chroot

# --- 3. Pakete installieren ---------------------------------------------------
log "3/10 Pakete installieren (Kernel, live-boot, SSH, Forensik-Werkzeuge)"
chroot_run apt-get update -qq
chroot_run apt-get install -y --no-install-recommends \
  linux-image-generic \
  live-boot \
  systemd-sysv systemd udev \
  openssh-server \
  iproute2 isc-dhcp-client ca-certificates \
  smartmontools gddrescue nvme-cli parted rsync util-linux python3 sudo \
  ntfs-3g e2fsprogs systemd-resolved \
  wpasupplicant wireless-regdb rfkill iw \
  wireguard-tools resolvconf \
  tmux screen openssh-client sshfs htop nano \
  iputils-ping curl wget lynx less
# pico als gewohnter Aufrufname für nano
ln -sf /usr/bin/nano "$ROOTFS/usr/bin/pico"

# --- 4. Verbotene Pakete entfernen -------------------------------------------
log "4/10 cloud-init/snapd/udisks2 entfernen (falls vorhanden)"
chroot_run apt-get purge -y --ignore-missing cloud-init snapd udisks2 udisks2-broken 2>/dev/null || true
rm -rf "$ROOTFS/etc/cloud"
mkdir -p "$ROOTFS/etc/cloud"
: > "$ROOTFS/etc/cloud/cloud-init.disabled"

# --- 5. Forensische udev-Regel ------------------------------------------------
log "5/10 udev-Regeln und Maskierungen"
RESCUE_DISK_SERIAL="${RESCUE_DISK_SERIAL:-__KEINE__}"
cat > "$ROOTFS/etc/udev/rules.d/99-forensic-ro.rules" <<EOF
# ForensTux: externe/angeschlossene Platten beim Hinzufügen auf Block-Ebene
# schreibgeschützt setzen (blockdev --setro). Kein Automounter.
# Ausnahme: die Zielplatte mit ID_SERIAL=$RESCUE_DISK_SERIAL (RESCUE_DISK_SERIAL in
# forenstux.conf) bleibt beschreibbar, damit ddrescue darauf sichern kann.
SUBSYSTEM=="block", ENV{DEVTYPE}=="disk", ENV{ID_BUS}=="usb|ata", ENV{ID_SERIAL}!="$RESCUE_DISK_SERIAL", RUN+="/sbin/blockdev --setro /dev/%k"
SUBSYSTEM=="block", ENV{DEVTYPE}=="partition", ENV{ID_BUS}=="usb|ata", ENV{ID_SERIAL}!="$RESCUE_DISK_SERIAL", RUN+="/sbin/blockdev --setro /dev/%k"
# udisks/Desktop-Schichten ignorieren diese Geräte vollständig
ENV{UDISKS_IGNORE}="1", ENV{UDISKS_AUTO}="0", ENV{UDISKS_PRESENTATION_HIDE}="1"
EOF

# Dienste maskieren, die ungefragt auf Block-Devices schreiben oder Netze/Firmware anfassen
chroot_run systemctl mask \
  udisks2.service udisks2 \
  snapd.service snapd.socket snapd.seeded.service \
  cloud-init.service cloud-init-local.service cloud-config.service cloud-final.service \
  apt-daily.service apt-daily.timer apt-daily-upgrade.service apt-daily-upgrade.timer \
  unattended-upgrades.service \
  e2scrub_reap.service e2scrub_all.timer \
  fstrim.timer systemd-pstore.service \
  >/dev/null 2>&1 || true

# --- 6. Agent-Benutzer, Startbenutzer, SSH ------------------------------------
log "6/10 Benutzer forensic-agent und $ADMIN_USER anlegen, SSH härten"
chroot_run groupadd -f sudo
chroot_run useradd -m -s /bin/bash forensic-agent || true
chroot_run passwd -l forensic-agent >/dev/null 2>&1 || true

mkdir -p "$ROOTFS/home/forensic-agent/.ssh"
chmod 0700 "$ROOTFS/home/forensic-agent/.ssh"
cat > "$ROOTFS/home/forensic-agent/.ssh/authorized_keys" <<EOF
command="/usr/local/bin/forensic-agent-wrapper.py",no-port-forwarding,no-X11-forwarding,no-agent-forwarding,no-pty $AGENT_PUBKEY
EOF
chmod 0600 "$ROOTFS/home/forensic-agent/.ssh/authorized_keys"
chroot_run chown -R forensic-agent:forensic-agent /home/forensic-agent/.ssh

# Startbenutzer aus der Konfiguration (Passwort-Zugang + sudo)
if ! chroot_run id -u "$ADMIN_USER" >/dev/null 2>&1; then
  chroot_run useradd -m -s /bin/bash -G sudo "$ADMIN_USER"
fi
if [ -n "$ADMIN_PASSWORD" ]; then
  printf '%s:%s\n' "$ADMIN_USER" "$ADMIN_PASSWORD" | chroot_run chpasswd
elif [ -n "$ADMIN_PASSWORD_HASH" ]; then
  chroot_run usermod -p "$ADMIN_PASSWORD_HASH" "$ADMIN_USER"
fi
if [ -n "$ADMIN_PUBKEY" ]; then
  mkdir -p "$ROOTFS/home/$ADMIN_USER/.ssh"
  chmod 0700 "$ROOTFS/home/$ADMIN_USER/.ssh"
  echo "$ADMIN_PUBKEY" > "$ROOTFS/home/$ADMIN_USER/.ssh/authorized_keys"
  chmod 0600 "$ROOTFS/home/$ADMIN_USER/.ssh/authorized_keys"
  chroot_run chown -R "$ADMIN_USER:$ADMIN_USER" "/home/$ADMIN_USER/.ssh"
fi

# Zielplatten-Helfer im Home des Startbenutzers: ~/destination-mount.sh
cat > "$ROOTFS/home/$ADMIN_USER/destination-mount.sh" <<'DESTEOF'
#!/bin/bash
# =============================================================================
# destination-mount.sh — ForensTux 0.5.0-beta
#
# Zielplatte für Rettungsbilder auswählen, beschreibbar machen und nach
# /srv/forensic-images einhängen.
#
#   ~/destination-mount.sh              Platten auflisten und auswählen
#   ~/destination-mount.sh /dev/sdb     Platte direkt wählen
#   ~/destination-mount.sh --status     zeigen, was eingehängt ist
#   ~/destination-mount.sh --help       diese Hilfe
#
# Die udev-Regel 99-forensic-ro.rules setzt angeschlossene Platten beim
# Hinzufügen auf schreibgeschützt (blockdev --setro). Beschreibbar bleibt beim
# Start nur eine Platte, deren ID_SERIAL in forenstux.conf als
# RESCUE_DISK_SERIAL eingetragen ist. Dieses Skript hebt den Schreibschutz für
# die jetzt gewählte Platte auf (blockdev --setrw) und hängt sie ein.
# =============================================================================
set -u

IMAGE_DIR=/srv/forensic-images
SUDO=""
if [ "$(id -u)" -ne 0 ]; then
  SUDO="sudo"
fi

die() { echo "FEHLER: $*" >&2; exit 1; }

usage() {
  cat <<'HILFE'
destination-mount.sh — Zielplatte für Rettungsbilder bereitstellen

  ~/destination-mount.sh              Platten auflisten und auswählen
  ~/destination-mount.sh /dev/sdb     Platte direkt wählen
  ~/destination-mount.sh --status     zeigen, was eingehängt ist
  ~/destination-mount.sh --help       diese Hilfe

Die gewählte Platte wird auf Schreibzugriff gestellt (blockdev --setrw) und
mit ihrer ersten Partition, die ein Dateisystem trägt, auf /srv/forensic-images
eingehängt. Den angezeigten Wert ID_SERIAL für den nächsten Start in
forenstux.conf als RESCUE_DISK_SERIAL eintragen.
HILFE
}

id_serial() {
  udevadm info --query=property --name="$1" 2>/dev/null \
    | sed -n 's/^ID_SERIAL=//p' | head -n 1
}

is_ro() {
  local ro
  ro="$(lsblk -dn -o RO "$1" 2>/dev/null | tr -d '[:space:]')"
  [ "$ro" = "1" ]
}

# Platte, die / oder das Live-Medium trägt, wird nie angefasst.
is_system_disk() {
  local dev="$1" name src mp
  name="$(basename "$dev")"
  while read -r src mp; do
    [ -z "$src" ] && continue
    case "$src" in
      "/dev/$name"|"/dev/$name"[0-9]*)
        case "$mp" in
          /|/cdrom|/isodev|/run/live/*|/boot|/boot/*) return 0 ;;
        esac ;;
    esac
  done < <(lsblk -n -o PATH,MOUNTPOINT 2>/dev/null)
  return 1
}

# Erste Partition (oder die Platte selbst) mit Dateisystem.
data_target() {
  local dev="$1" name fstype
  while read -r name fstype; do
    [ -n "$fstype" ] && { echo "/dev/$name"; return 0; }
  done < <(lsblk -n -o NAME,FSTYPE "$dev" 2>/dev/null)
  return 1
}

list_disks() {
  local name size type model
  lsblk -dn -o NAME,SIZE,TYPE,MODEL 2>/dev/null | while read -r name size type model; do
    [ "$type" = "disk" ] || continue
    case "$name" in
      sr*|loop*|zram*|ram*|fd*) continue ;;
    esac
    echo "/dev/$name|$size|$model"
  done
}

show_status() {
  if [ -d "$IMAGE_DIR" ] && mountpoint -q "$IMAGE_DIR" 2>/dev/null; then
    echo "Eingehängt: $(findmnt -no SOURCE,FSTYPE "$IMAGE_DIR" 2>/dev/null) -> $IMAGE_DIR"
    echo "Dateisystem: $(stat -f -c %T "$IMAGE_DIR" 2>/dev/null)"
    df -h "$IMAGE_DIR" | tail -n 1
    ls -1 "$IMAGE_DIR" 2>/dev/null | head -n 20
  else
    echo "$IMAGE_DIR ist nicht eingehängt."
    exit 1
  fi
}

choose_disk() {
  local -a devs=()
  local line dev size model i sel serial ro
  while IFS= read -r line; do
    [ -n "$line" ] && devs+=("$line")
  done < <(list_disks)
  if [ "${#devs[@]}" -eq 0 ]; then
    die "keine Platte gefunden (nur das Live-Medium angeschlossen?)"
  fi

  echo "Angeschlossene Platten:" >&2
  printf '  %-3s %-11s %-6s %-4s %-34s %s\n' "Nr" "Gerät" "Größe" "RO" "ID_SERIAL" "Modell" >&2
  for i in "${!devs[@]}"; do
    IFS='|' read -r dev size model <<<"${devs[$i]}"
    serial="$(id_serial "$dev")"
    [ -n "$serial" ] || serial="-"
    ro="nein"
    is_ro "$dev" && ro="ja"
    printf '  %-3s %-11s %-6s %-4s %-34s %s\n' "$((i + 1))" "$dev" "$size" "$ro" "${serial:0:34}" "$model" >&2
  done

  # Kernel-Meldungen der angeschlossenen Platten (dmesg) zur Kontrolle.
  echo >&2
  echo "dmesg (USB/SATA/NVMe):" >&2
  ($SUDO dmesg 2>/dev/null || true) | grep -iE 'usb-storage|sd[a-z]|nvme' | tail -n 6 | sed 's/^/  /' >&2
  echo >&2
  read -r -p "Nummer oder Gerät (z.B. 1 oder /dev/sdb), leer = Abbruch: " sel || true
  [ -n "${sel:-}" ] || exit 0

  if [[ "$sel" =~ ^[0-9]+$ ]]; then
    if [ "$sel" -ge 1 ] && [ "$sel" -le "${#devs[@]}" ]; then
      dev="${devs[$((sel - 1))]%%|*}"
    else
      die "ungültige Nummer: $sel"
    fi
  else
    dev="$sel"
  fi
  echo "$dev"
}

main() {
  local dev="${1:-}" serial target fstype

  case "${dev:-}" in
    --help|-h) usage; exit 0 ;;
    --status)  show_status; exit $? ;;
  esac

  if [ -z "${dev:-}" ]; then
    dev="$(choose_disk)" || exit 1
    [ -n "$dev" ] || exit 1
  fi

  case "$dev" in
    /dev/sr*|/dev/loop*|/dev/zram*|/dev/ram*|/dev/fd*)
      die "kein Beschreibziel: $dev" ;;
    /dev/sd[a-z]*|/dev/hd[a-z]*|/dev/vd[a-z]*|/dev/nvme[0-9]*n[0-9]*)
      ;;
    *) die "erwartet wird z.B. /dev/sdb — erhalten: $dev" ;;
  esac
  # Wenn eine Partition angegeben wurde, die Platte meinen.
  if [ "$(lsblk -dn -o TYPE "$dev" 2>/dev/null | tr -d '[:space:]')" = "part" ]; then
    dev="$(lsblk -dn -o PKNAME "$dev" 2>/dev/null | tr -d '[:space:]')"
    [ -n "$dev" ] || die "Gerät nicht gefunden oder keine Platte"
    dev="/dev/$dev"
  fi

  [ -b "$dev" ] || die "Gerät nicht vorhanden: $dev"
  if is_system_disk "$dev"; then
    die "$dev trägt das System oder das Live-Medium und wird nicht beschrieben."
  fi

  serial="$(id_serial "$dev")"
  target="$(data_target "$dev")" || die "keine Partition mit Dateisystem auf $dev gefunden (bitte zuerst mit parted/Dateisystem einrichten)."

  if mountpoint -q "$IMAGE_DIR" 2>/dev/null; then
    if [ "$(findmnt -no SOURCE "$IMAGE_DIR" 2>/dev/null)" = "$target" ]; then
      fstype="$(stat -f -c %T "$IMAGE_DIR" 2>/dev/null)"
      echo "Schon eingehängt: $target ($fstype) -> $IMAGE_DIR"
      exit 0
    fi
    die "$IMAGE_DIR ist bereits belegt mit $(findmnt -no SOURCE "$IMAGE_DIR" 2>/dev/null). Bitte zuerst aushängen (sudo umount $IMAGE_DIR)."
  fi

  if is_ro "$dev"; then
    $SUDO blockdev --setrw "$dev" || die "blockdev --setrw $dev fehlgeschlagen"
  fi
  if is_ro "$target"; then
    $SUDO blockdev --setrw "$target" || die "blockdev --setrw $target fehlgeschlagen"
  fi

  $SUDO mkdir -p "$IMAGE_DIR" || die "kann $IMAGE_DIR nicht anlegen"
  $SUDO mount "$target" "$IMAGE_DIR" || die "mount $target -> $IMAGE_DIR fehlgeschlagen"

  fstype="$(stat -f -c %T "$IMAGE_DIR" 2>/dev/null)"
  echo
  echo "Ziel bereit."
  echo "  Platte:    $dev  (ID_SERIAL=${serial:-unbekannt})"
  echo "  Eingehängt: $target ($fstype) -> $IMAGE_DIR"
  echo "  ddrescue kann jetzt über den Wrapper nach $IMAGE_DIR schreiben."
  if [ -n "$serial" ]; then
    echo "  Für den nächsten Start in forenstux.conf eintragen:"
    echo "      RESCUE_DISK_SERIAL=\"$serial\""
  else
    echo "  HINWEIS: keine ID_SERIAL gefunden (udevadm lieferte keinen Wert); die"
    echo "  Platte bleibt nach dem nächsten Start schreibgeschützt."
  fi
}

main "$@"
DESTEOF
chmod 0755 "$ROOTFS/home/$ADMIN_USER/destination-mount.sh"
chroot_run chown "$ADMIN_USER:$ADMIN_USER" "/home/$ADMIN_USER/destination-mount.sh"

cat > "$ROOTFS/etc/sudoers.d/forenstux-sudo" <<EOF
# ForensTux-Startbenutzer: volle Rechte über sudo (Passwort des Benutzers)
$ADMIN_USER ALL=(ALL:ALL) ALL
EOF
chmod 0440 "$ROOTFS/etc/sudoers.d/forenstux-sudo"

# Root lokal sperren (SSH ohnehin PermitRootLogin no)
chroot_run passwd -l root >/dev/null 2>&1 || true

# SSHD-Konfiguration (00- gewinnt gegen spätere Include-Dateien)
cat > "$ROOTFS/etc/ssh/sshd_config.d/00-forenstux.conf" <<EOF
# Ubuntu Mini ForensTux — SSH-Härtung
PasswordAuthentication yes
KbdInteractiveAuthentication no
PermitEmptyPasswords no
PermitRootLogin no
PubkeyAuthentication yes
AllowUsers forensic-agent $ADMIN_USER
AllowAgentForwarding no
AllowTcpForwarding no
X11Forwarding no
PermitTunnel no
EOF
mkdir -p "$ROOTFS/etc/ssh/sshd_config.d"
chroot_run ssh-keygen -A >/dev/null 2>&1 || true
chroot_run systemctl enable ssh.service >/dev/null 2>&1 || true
chroot_run systemctl enable serial-getty@ttyS0.service >/dev/null 2>&1 || true

# --- 7. Wrapper-Skript + sudoers ---------------------------------------------
log "7/10 forensic-agent-wrapper.py und sudoers einrichten"
[ -x "$ROOTFS/usr/sbin/smartctl" ] || die "smartctl nicht unter /usr/sbin gefunden."
[ -x "$ROOTFS/usr/bin/ddrescue" ] || die "ddrescue nicht unter /usr/bin gefunden."
[ -x "$ROOTFS/usr/bin/systemd-run" ] || die "systemd-run nicht unter /usr/bin gefunden."

cat > "$ROOTFS/usr/local/bin/forensic-agent-wrapper.py" <<'EOF'
#!/usr/bin/env python3
# =============================================================================
# forensic-agent-wrapper.py — Ubuntu Mini ForensTux
# Version: 0.5.0-beta
#
# SSH-ForcedCommand-Wrapper. Führt ausschließlich Whitelist-Befehle aus und
# liefert JSON. Kein Shell-Zugang, keine freien Argumente.
#
#   lsblk
#   smart <dev>                     z.B. /dev/sda oder /dev/nvme0n1
#   rescue-start <dev> <job-id>
#   rescue-status <job-id>
# =============================================================================
import json
import os
import re
import subprocess
import sys
from pathlib import Path

VERSION = "0.5.0-beta"
IMAGE_DIR = Path("/srv/forensic-images")
SYSTEMD_RUN = "/usr/bin/systemd-run"
SYSTEMCTL = "systemctl"
UNIT_PREFIX = "forenstux-rescue-"
TMPFS_TYPES = {"tmpfs", "ramfs", "overlay", "squashfs", "iso9660", "devtmpfs"}
SMARTCTL = "/usr/sbin/smartctl"
DDRESCUE = "/usr/bin/ddrescue"
SUDO = "/usr/bin/sudo"

DEVICE_RE = re.compile(r"^/dev/(sd[a-z]{1,4}|hd[a-z]{1,4}|vd[a-z]{1,4}|nvme\d+n\d+)$")
JOB_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")


def emit(obj, rc=0):
    sys.stdout.write(json.dumps(obj, indent=2) + "\n")
    sys.stdout.flush()
    sys.exit(rc)


def err(msg, rc=1):
    emit({"ok": False, "version": VERSION, "error": msg}, rc)


def check_device(dev):
    if not DEVICE_RE.match(dev):
        err("Ungültiges Gerät: nur /dev/sdX, /dev/hdX, /dev/vdX oder /dev/nvmeXnY erlaubt.")
    if not os.path.exists(dev):
        err("Gerät nicht vorhanden: %s" % dev)
    return dev


def check_job(job):
    if not JOB_RE.match(job):
        err("Ungültige job-id: nur [A-Za-z0-9._-], 1..64 Zeichen, Start alphanumerisch.")
    return job


def unit_name(job):
    return "%s%s.service" % (UNIT_PREFIX, job)


def dir_fs_type(path):
    try:
        p = subprocess.run(["stat", "-f", "-c", "%T", str(path)],
                           capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return "unbekannt"
    if p.returncode != 0:
        return "unbekannt"
    return p.stdout.strip() or "unbekannt"


def check_storage():
    # Nie in ein RAM-tmpfs (oder das ISO-Overlay) schreiben: das Bild muss auf
    # eine vorbereitete Zielplatte (sshfs/NFS oder per RESCUE_DISK_SERIAL
    # ausgenommene Platte) zeigen.
    if not IMAGE_DIR.is_dir():
        err("Bildordner fehlt: %s" % IMAGE_DIR)
    fstype = dir_fs_type(IMAGE_DIR)
    if fstype in TMPFS_TYPES:
        err("Ziel %s liegt auf %s (RAM/Overlay). Bitte sshfs/NFS dorthin einhängen "
            "oder in forenstux.conf RESCUE_DISK_SERIAL setzen und die Zielplatte "
            "dort einhängen." % (IMAGE_DIR, fstype))
    return fstype


def run_json(argv):
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=120)
    except subprocess.TimeoutExpired:
        err("Zeitlimit überschritten.")
    if p.returncode != 0 and not p.stdout.strip():
        err("Aufruf fehlgeschlagen (rc=%d): %s" % (p.returncode, p.stderr.strip()[:500]))
    return p


def cmd_lsblk(args):
    if args:
        err("lsblk erwartet keine Argumente.")
    p = run_json(["lsblk", "-J", "-o", "NAME,SIZE,TYPE,RO,MOUNTPOINT,MODEL"])
    try:
        data = json.loads(p.stdout)
    except ValueError:
        err("lsblk lieferte kein JSON.")
    emit({"ok": True, "version": VERSION, "command": "lsblk", "data": data})


def cmd_smart(args):
    if len(args) != 1:
        err("Aufruf: smart <dev>")
    dev = check_device(args[0])
    p = run_json([SUDO, "-n", SMARTCTL, "-a", "-j", dev])
    try:
        data = json.loads(p.stdout)
    except ValueError:
        err("smartctl lieferte kein JSON.")
    emit({"ok": True, "version": VERSION, "command": "smart", "device": dev, "data": data})


def pid_running(job):
    # Suche nach einem ddrescue-Prozess, der das Mapfile dieses Jobs nutzt.
    want = ("%s.map" % job).encode()
    for entry in Path("/proc").iterdir():
        if not entry.name.isdigit():
            continue
        try:
            cmdline = (entry / "cmdline").read_bytes()
        except OSError:
            continue
        if b"ddrescue" in cmdline and want in cmdline:
            return True
    return False


def cmd_rescue_start(args):
    if len(args) != 2:
        err("Aufruf: rescue-start <dev> <job-id>")
    dev = check_device(args[0])
    job = check_job(args[1])
    img = IMAGE_DIR / ("%s.img" % job)
    mp = IMAGE_DIR / ("%s.map" % job)
    if img.exists() or mp.exists():
        err("Job existiert bereits: %s" % job)
    fstype = check_storage()
    unit = unit_name(job)
    # Abbruch beim ersten Fehler, kein Wiederholen, Non-Scraping (-n), Force (-f).
    # Eigene systemd-Unit, damit der lange Lauf SSH-/WireGuard-Timeouts
    # überlebt und nicht am Benutzer-Session-Ende stirbt.
    argv = [SUDO, "-n", SYSTEMD_RUN, "--unit=" + unit.removesuffix(".service"),
            "--description=ForensTux ddrescue " + job, "--collect",
            "--property=Type=exec",
            DDRESCUE, "-f", "-n", dev, str(img), str(mp)]
    try:
        p = subprocess.run(argv, capture_output=True, text=True, timeout=30)
    except (OSError, subprocess.TimeoutExpired) as e:
        err("Start fehlgeschlagen: %s" % e)
    if p.returncode != 0:
        err("Start fehlgeschlagen (rc=%d): %s" % (p.returncode, p.stderr.strip()[:500]))
    emit({"ok": True, "version": VERSION, "command": "rescue-start",
          "device": dev, "job_id": job, "image": str(img), "map": str(mp),
          "unit": unit, "storage_fs": fstype})


def unit_active(job):
    try:
        p = subprocess.run([SYSTEMCTL, "is-active", unit_name(job)],
                           capture_output=True, text=True, timeout=10)
    except (OSError, subprocess.TimeoutExpired):
        return False
    return p.stdout.strip() in ("active", "activating", "deactivating")


def cmd_rescue_status(args):
    if len(args) != 1:
        err("Aufruf: rescue-status <job-id>")
    job = check_job(args[0])
    mp = IMAGE_DIR / ("%s.map" % job)
    img = IMAGE_DIR / ("%s.img" % job)
    if not mp.exists():
        err("Kein Job mit dieser Kennung: %s" % job)
    try:
        lines = mp.read_text(errors="replace").splitlines()
    except OSError as e:
        err("Mapfile nicht lesbar: %s" % e)
    img_size = img.stat().st_size if img.exists() else 0
    emit({"ok": True, "version": VERSION, "command": "rescue-status",
          "job_id": job, "running": bool(unit_active(job) or pid_running(job)),
          "unit": unit_name(job),
          "image": str(img), "image_bytes": img_size,
          "map": str(mp), "map_lines": lines})


def main():
    if "SSH_ORIGINAL_COMMAND" not in os.environ:
        err("Nur als SSH-ForcedCommand erlaubt.")
    raw = os.environ.get("SSH_ORIGINAL_COMMAND", "").strip()
    if not raw:
        err("Kein Befehl angegeben. Whitelist: lsblk | smart <dev> | rescue-start <dev> <job-id> | rescue-status <job-id>")
    parts = raw.split()
    cmd, args = parts[0], parts[1:]
    handlers = {
        "lsblk": cmd_lsblk,
        "smart": cmd_smart,
        "rescue-start": cmd_rescue_start,
        "rescue-status": cmd_rescue_status,
    }
    if cmd not in handlers:
        err("Befehl nicht erlaubt: %s" % cmd)
    handlers[cmd](args)


if __name__ == "__main__":
    try:
        main()
    except SystemExit:
        raise
    except Exception as e:  # immer JSON zurückgeben
        err("Interner Fehler: %s" % e)
EOF
chmod 0755 "$ROOTFS/usr/local/bin/forensic-agent-wrapper.py"
mkdir -p "$ROOTFS/srv/forensic-images"
chmod 0755 "$ROOTFS/srv/forensic-images"
chown root:root "$ROOTFS/srv/forensic-images"

cat > "$ROOTFS/etc/sudoers.d/forensic-agent" <<'EOF'
# ForensTux: der Agent darf nur smartctl, ddrescue und systemd-run (asynchrone
# ddrescue-Jobs) starten. Argumente prüft der Wrapper.
# Niemals blockdev, mount, dd, mkfs oder eine Shell.
Defaults:forensic-agent !requiretty
forensic-agent ALL=(root) NOPASSWD: /usr/sbin/smartctl, /usr/bin/ddrescue, /usr/bin/systemd-run
EOF
chmod 0440 "$ROOTFS/etc/sudoers.d/forensic-agent"
chroot_run visudo -cf /etc/sudoers.d/forensic-agent >/dev/null || die "sudoers forensic-agent ungültig"
chroot_run visudo -cf /etc/sudoers.d/forenstux-sudo >/dev/null || die "sudoers forenstux-sudo ungültig"

# --- 8. Netzwerk & Boot -------------------------------------------------------
log "8/10 Netzwerk ($NET_MODE)${WIFI_SSID:+, WLAN $WIFI_SSID auf $WIFI_INTERFACE} und Hostname"
echo "forenstux" > "$ROOTFS/etc/hostname"
cat > "$ROOTFS/etc/hosts" <<'EOF'
127.0.0.1 localhost
127.0.1.1 forenstux
::1 localhost ip6-localhost ip6-loopback
EOF
mkdir -p "$ROOTFS/etc/systemd/network"

# Netzwerkteil für DHCP oder feste IP (wird für Kabel und WLAN verwendet)
write_net_section() {
  if [ "$NET_MODE" = "dhcp" ]; then
    printf '[Network]\nDHCP=ipv4\n\n[DHCPv4]\nUseDNS=yes\n'
  else
    printf '[Network]\nAddress=%s/%s\nGateway=%s\n' "$STATIC_IP" "$STATIC_PREFIX" "$STATIC_GATEWAY"
    local d
    for d in $DNS_SERVERS; do printf 'DNS=%s\n' "$d"; done
  fi
}

{
  printf '[Match]\nName=en* eth*\n\n'
  write_net_section
} > "$ROOTFS/etc/systemd/network/20-wired.network"

if [ -n "$WIFI_SSID" ]; then
  mkdir -p "$ROOTFS/etc/wpa_supplicant"
  WPA_CONF="$ROOTFS/etc/wpa_supplicant/wpa_supplicant-$WIFI_INTERFACE.conf"
  WIFI_SCAN=""
  [ "$WIFI_HIDDEN" = "yes" ] && WIFI_SCAN=$'    scan_ssid=1\n'
  if [ -n "$WIFI_PASSWORD" ]; then
    if [[ "$WIFI_PASSWORD" =~ ^[0-9a-fA-F]{64}$ ]]; then
      PSK_LINE="    psk=$WIFI_PASSWORD"
    else
      PSK_LINE="    psk=\"$(wpa_escape "$WIFI_PASSWORD")\""
    fi
    KEY_MGMT="WPA-PSK"
  else
    PSK_LINE=""
    KEY_MGMT="NONE"
  fi
  {
    printf 'ctrl_interface=DIR=/run/wpa_supplicant GROUP=netdev\n'
    printf 'update_config=0\n'
    printf 'country=%s\n\n' "$WIFI_COUNTRY"
    printf 'network={\n'
    printf '    ssid="%s"\n' "$(wpa_escape "$WIFI_SSID")"
    printf '%s' "$WIFI_SCAN"
    if [ -n "$PSK_LINE" ]; then printf '%s\n' "$PSK_LINE"; fi
    printf '    key_mgmt=%s\n' "$KEY_MGMT"
    printf '}\n'
  } > "$WPA_CONF"
  chmod 0600 "$WPA_CONF"

  cat > "$ROOTFS/etc/systemd/system/forenstux-wifi.service" <<EOF
[Unit]
Description=ForensTux WLAN ($WIFI_INTERFACE)
After=network-pre.target
Before=network.target

[Service]
Type=simple
ExecStartPre=-/usr/sbin/rfkill unblock wifi
ExecStart=/sbin/wpa_supplicant -Dnl80211,wext -i$WIFI_INTERFACE -c/etc/wpa_supplicant/wpa_supplicant-$WIFI_INTERFACE.conf
Restart=always
RestartSec=5

[Install]
WantedBy=multi-user.target
EOF
  chroot_run systemctl enable forenstux-wifi.service >/dev/null 2>&1 || true

  {
    printf '[Match]\nName=%s\n\n' "$WIFI_INTERFACE"
    write_net_section
  } > "$ROOTFS/etc/systemd/network/30-wifi.network"
fi

if [ "$WG_AN" = "1" ]; then
  mkdir -p "$ROOTFS/etc/wireguard"
  cp -f "$WG_CONF_FILE" "$ROOTFS/etc/wireguard/wg0.conf"
  chmod 0600 "$ROOTFS/etc/wireguard/wg0.conf"
  chroot_run systemctl enable wg-quick@wg0.service >/dev/null 2>&1 || true
fi

rm -f "$ROOTFS/etc/resolv.conf"
ln -s /run/systemd/resolve/stub-resolv.conf "$ROOTFS/etc/resolv.conf"
chroot_run systemctl enable systemd-networkd.service >/dev/null 2>&1 || true
chroot_run systemctl enable systemd-resolved.service >/dev/null 2>&1 || true

# --- 9. Aufräumen, Initrd, SquashFS, ISO -------------------------------------
log "9/10 Aufräumen, Initrd neu bauen, SquashFS erzeugen"
rm -f "$ROOTFS/usr/sbin/policy-rc.d"
: > "$ROOTFS/etc/machine-id"
rm -rf "$ROOTFS/var/cache/apt/archives/"*.deb "$ROOTFS/var/lib/apt/lists/"*
rm -rf "$ROOTFS/tmp/"* "$ROOTFS/run/"* 2>/dev/null || true
cat > "$ROOTFS/etc/fstab" <<'EOF'
# Ubuntu Mini ForensTux — kein Eintrag, Root kommt vom Live-SquashFS
EOF

chroot_run update-initramfs -u -k all

KERNEL="$(ls -1 "$ROOTFS"/boot/vmlinuz-* | sort -V | tail -1)"
INITRD="$(ls -1 "$ROOTFS"/boot/initrd.img-* | sort -V | tail -1)"
[ -f "$KERNEL" ] || die "Kein Kernel in /boot gefunden."
[ -f "$INITRD" ] || die "Keine Initrd in /boot gefunden."
cp -f "$KERNEL" "$ISODIR/live/vmlinuz"
cp -f "$INITRD" "$ISODIR/live/initrd.img"

# Chroot-Mounts lösen, bevor das SquashFS gepackt wird
cleanup
CHROOT_MOUNTED=0

mksquashfs "$ROOTFS" "$ISODIR/live/filesystem.squashfs" -comp zstd -noappend -no-progress -quiet

cat > "$ISODIR/boot/grub/grub.cfg" <<'EOF'
# Ubuntu Mini ForensTux — GRUB (BIOS + UEFI)
insmod serial
terminal_input console serial
terminal_output console serial
set timeout=3
set default=0

menuentry "Ubuntu Mini ForensTux (headless, read-only)" {
    linux /live/vmlinuz boot=live components console=tty0 console=ttyS0,115200n8 loglevel=4
    initrd /live/initrd.img
}

menuentry "Ubuntu Mini ForensTux (verbose debug, Serial)" {
    linux /live/vmlinuz boot=live components console=ttyS0,115200n8 debug
    initrd /live/initrd.img
}
EOF

log "ISO bauen (grub-mkrescue, hybrid UEFI + BIOS)"
grub-mkrescue -o "$OUTISO" "$ISODIR" -- -volid "FORENSTUX" >/dev/null

# --- 10. Build-Check ----------------------------------------------------------
log "10/10 Build-Check"
[ -s "$OUTISO" ] || die "ISO wurde nicht erzeugt."
ISO_SIZE="$(stat -c%s "$OUTISO")"
echo "ISO: $OUTISO"
echo "ISO-Größe: $ISO_SIZE Bytes ($((ISO_SIZE / 1024 / 1024)) MiB)"
ls -lh "$OUTISO"

SQUASH="$ISODIR/live/filesystem.squashfs"
SQUASH_LIST="$(unsquashfs -ll "$SQUASH" 2>/dev/null || true)"
grep -q 'etc/udev/rules.d/99-forensic-ro.rules' <<<"$SQUASH_LIST" \
  || die "Build-Check: 99-forensic-ro.rules fehlt im SquashFS."
grep -q 'usr/local/bin/forensic-agent-wrapper.py' <<<"$SQUASH_LIST" \
  || die "Build-Check: forensic-agent-wrapper.py fehlt im SquashFS."
echo "Build-Check: 99-forensic-ro.rules  OK (in SquashFS)"
echo "Build-Check: forensic-agent-wrapper.py  OK (in SquashFS)"
grep -q 'etc/sudoers.d/forenstux-sudo' <<<"$SQUASH_LIST" \
  || die "Build-Check: sudoers forenstux-sudo fehlt im SquashFS."
grep -q "home/${ADMIN_USER}/destination-mount.sh" <<<"$SQUASH_LIST" \
  || die "Build-Check: destination-mount.sh fehlt im SquashFS."
echo "Build-Check: destination-mount.sh  OK (in SquashFS)"
grep -q "^${ADMIN_USER}:" "$ROOTFS/etc/passwd" \
  || die "Build-Check: Benutzer $ADMIN_USER fehlt in /etc/passwd."
grep -q "^${ADMIN_USER} ALL=(ALL:ALL) ALL\$" "$ROOTFS/etc/sudoers.d/forenstux-sudo" \
  || die "Build-Check: sudo-Regel für $ADMIN_USER fehlt."
grep -q '^PasswordAuthentication yes$' "$ROOTFS/etc/ssh/sshd_config.d/00-forenstux.conf" \
  || die "Build-Check: SSH-Passwortanmeldung ist nicht aktiv."
if [ "$NET_MODE" = "static" ]; then
  grep -q '^Address=' "$ROOTFS/etc/systemd/network/20-wired.network" \
    || die "Build-Check: feste IP fehlt in 20-wired.network."
fi
if [ -n "$WIFI_SSID" ]; then
  [ -s "$ROOTFS/etc/wpa_supplicant/wpa_supplicant-$WIFI_INTERFACE.conf" ] \
    || die "Build-Check: WLAN-Konfiguration fehlt."
  grep -q 'ssid=' "$ROOTFS/etc/wpa_supplicant/wpa_supplicant-$WIFI_INTERFACE.conf" \
    || die "Build-Check: SSID fehlt in der WLAN-Konfiguration."
fi
if [ "$WG_AN" = "1" ]; then
  WG_CONF="$ROOTFS/etc/wireguard/wg0.conf"
  [ -s "$WG_CONF" ] || die "Build-Check: WireGuard-Konfiguration fehlt."
  grep -q '^[[:space:]]*PrivateKey[[:space:]]*=' "$WG_CONF" || die "Build-Check: PrivateKey fehlt in wg0.conf."
  [ -L "$ROOTFS/etc/systemd/system/multi-user.target.wants/wg-quick@wg0.service" ] \
    || die "Build-Check: Dienst wg-quick@wg0 ist nicht aktiviert."
fi
for t in tmux screen ssh sshfs htop nano ping curl wget lynx less; do
  [ -x "$ROOTFS/usr/bin/$t" ] || die "Build-Check: Werkzeug $t fehlt im Image."
done
if [ ! -e "$ROOTFS/usr/bin/pico" ] && [ ! -L "$ROOTFS/usr/bin/pico" ]; then
  die "Build-Check: pico fehlt im Image."
fi
echo "Build-Check: Werkzeuge tmux/screen/ssh/sshfs/htop/nano(pico)/ping/curl/wget/lynx/less  OK"
echo "Build-Check: Startbenutzer $ADMIN_USER + sudo  OK"
echo "Build-Check: SSH-Passwortanmeldung  OK"
echo "Build-Check: Netzwerk $NET_MODE  OK"
[ -n "$WIFI_SSID" ] && echo "Build-Check: WLAN $WIFI_SSID auf $WIFI_INTERFACE  OK"
[ "$WG_AN" = "1" ] && echo "Build-Check: WireGuard wg0 (wg-quick@wg0)  OK"
INITRD_LIST="$(lsinitramfs "$INITRD" 2>/dev/null || true)"
if grep -q 'scripts/live' <<<"$INITRD_LIST"; then
  echo "Build-Check: live-boot-Hooks in Initrd  OK"
else
  echo "WARNUNG: live-boot-Hooks ('scripts/live') nicht in Initrd gefunden."
fi
echo "Zugang: Benutzer $ADMIN_USER (Passwort, sudo), forensic-agent (nur SSH-Key)"
echo "Fertig. Version $VERSION"
#EOF
