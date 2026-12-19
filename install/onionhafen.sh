#!/usr/bin/env bash
# =============================================================================
#  🧅 OnionHafen – One-Click-Installer (Proxmox VE, LXC)
#  https://github.com/HatchetMan111/OnionServer
#
#  Ein unprivilegierter Debian-13-LXC bündelt das komplette Privatsphäre-Paket:
#    - Tor (native) mit 6 Hidden Services: Panel, Vaultwarden, PrivateBin,
#      SearXNG, FreshRSS, Linkding
#    - Docker Compose: Vaultwarden, PrivateBin, SearXNG (ausgehend über Tor),
#      FreshRSS, Linkding + optional Snowflake-Proxy
#    - FastAPI-/React-Panel (Port 8484): Status, LAN- und .onion-Links
#    - Onion-Adressen werden von Tor erzeugt; Dienste sind nur im LAN + Tor
#      erreichbar (kein Port-Forwarding nötig, keine öffentliche Exposition)
#
#  Installation (auf dem Proxmox-Host als root):
#    bash -c "$(wget -qLO - https://raw.githubusercontent.com/HatchetMan111/OnionServer/main/install/onionhafen.sh)"
#
#  Optionen (direkt hinter dem schließenden Anführungszeichen):
#    ... " --id 114 --ip 10.120.1.60/24 --gateway 10.120.1.1 --no-snowflake
#    ... " --update | ... " --status | ... " --uninstall | ... " --debug
# =============================================================================

# shellcheck disable=SC1111  # deutsche Anführungszeichen in Kommentaren sind Absicht
set -Eeuo pipefail

# ── Defaults ────────────────────────────────────────────────────────────────
INSTALLER_VERSION="1.0.0"
APP_NAME="OnionHafen"
APP_SLUG="onionhafen"
REPO_OWNER="HatchetMan111"
REPO_NAME="OnionServer"
REPO_BRANCH="main"
REPO_URL="https://github.com/${REPO_OWNER}/${REPO_NAME}"
RAW_BASE="https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}"
INNER_URL="${RAW_BASE}/install/onionhafen-inner.sh"
SOURCE_TARBALL_URL="https://codeload.github.com/${REPO_OWNER}/${REPO_NAME}/tar.gz/refs/heads/${REPO_BRANCH}"
# shellcheck disable=SC2016  # Single Quotes sind Absicht (Einzeiler-Vorlage)
ONE_LINER="bash -c \"\$(wget --no-cache -qLO - https://raw.githubusercontent.com/${REPO_OWNER}/${REPO_NAME}/${REPO_BRANCH}/install/onionhafen.sh)\""

CT_ID="${CT_ID:-${CTID:-}}"              # leer = automatisch (pvesh nextid / Fallback ab 200)
ID_SCAN_START=200
CT_HOSTNAME="${CT_HOSTNAME:-onionhafen}"
CT_STORAGE="${CT_STORAGE:-${STORAGE:-}}" # leer = automatisch (platzbewusste Wahl)
CT_ROOTFS="${CT_ROOTFS:-${DISK:-16}}"    # GB – Debian + 6 Images + App-Daten
CT_CORES="${CT_CORES:-${CPU:-4}}"        # vCPU – SearXNG + 4 Web-Apps
CT_MEMORY="${CT_MEMORY:-${RAM:-4096}}"   # MB – ca. 2–3 GB unter Last
CT_SWAP="${CT_SWAP:-1024}"               # MB
CT_BRIDGE="${CT_BRIDGE:-${BRIDGE:-vmbr0}}"
CT_IP_CONFIG="${CT_IP_CONFIG:-${CT_IP:-${STATIC_IP:-dhcp}}}"  # dhcp oder CIDR
CT_GATEWAY="${CT_GATEWAY:-${GATEWAY:-}}"
CT_PASSWORD="${CT_PASSWORD:-}"           # leer = generieren
PANEL_PORT="${PANEL_PORT:-${PORT:-8484}}"
SNOWFLAKE_ENABLED="${SNOWFLAKE_ENABLED:-1}"
TZ_NAME="${TZ_NAME:-Europe/Berlin}"

ACTION="install"
NON_INTERACTIVE=0
FORCE_RECREATE=0
DEBUG=0
INTERACTIVE=0
TMP_DIR=""
LOG_FILE="/tmp/${APP_SLUG}-installer-$(date +%Y%m%d-%H%M%S).log"
SCRIPT_DIR=""
SOURCE_LOCAL_TARBALL=""
TEMPLATE_VOLID=""
CT_IP_ACTUAL=""
ERROR_REPORTED=0

# ── Farben / Ausgabe ────────────────────────────────────────────────────────
if [[ -t 1 ]]; then
  GN=$'\033[1;32m'; YW=$'\033[1;33m'; RD=$'\033[1;31m'; BL=$'\033[1;34m'; CY=$'\033[1;36m'; BOLD=$'\033[1m'; NC=$'\033[0m'
else
  GN=""; YW=""; RD=""; BL=""; CY=""; BOLD=""; NC=""
fi
info() { printf '%s[INFO]%s %s\n' "$BL" "$NC" "$*"; }
ok()   { printf '%s[ OK ]%s %s\n' "$GN" "$NC" "$*"; }
warn() { printf '%s[WARN]%s %s\n' "$YW" "$NC" "$*" >&2; }
err()  { printf '%s[FAIL]%s %b\n' "$RD" "$NC" "$*" >&2; }
header() { printf '\n%s== %s ==%s\n' "$BOLD" "$*" "$NC"; }
die()  { err "$*"; exit 1; }

# ── Fehlerkette / Cleanup ──────────────────────────────────────────────────
cleanup() {
  if [[ -n "${TMP_DIR:-}" && -d "$TMP_DIR" ]]; then
    rm -rf "$TMP_DIR"
  fi
}
trap cleanup EXIT

on_error() {
  local ec=$1 line=$2 cmd=$3
  if (( ERROR_REPORTED == 1 )); then
    exit "$ec"
  fi
  ERROR_REPORTED=1
  trap - ERR
  {
    printf '\n==================== FEHLER ====================\n'
    printf 'Exit-Code : %s\n' "$ec"
    printf 'Zeile     : %s\n' "$line"
    printf 'Befehl    : %s\n' "$cmd"
    printf 'Aktion    : %s\n' "$ACTION"
    printf 'CTID      : %s\n' "${CT_ID:-<noch nicht gesetzt>}"
    printf '================================================\n'
  } >&2
  if [[ -n "${CT_ID:-}" ]] && command -v pct >/dev/null 2>&1 && pct status "$CT_ID" &>/dev/null; then
    info "Container-Diagnose (CT ${CT_ID}):"
    pct exec "$CT_ID" -- sh -c '
      echo "--- systemctl status tor onionhafen-panel ---"
      systemctl status tor onionhafen-panel --no-pager -l 2>/dev/null | tail -n 30 || true
      echo "--- journalctl -u tor / onionhafen-panel (je 20) ---"
      journalctl -u tor -n 20 --no-pager 2>/dev/null || true
      journalctl -u onionhafen-panel -n 20 --no-pager 2>/dev/null || true
      echo "--- docker ps -a ---"
      docker ps -a --filter label=com.docker.compose.project=onionhafen 2>/dev/null || true
      echo "--- Setup-Log (tail 30) ---"
      tail -n 30 /var/log/onionhafen-setup.log 2>/dev/null || true
    ' 2>/dev/null | sed 's/^/    /' || true
    info "Container ${CT_ID} wurde NICHT gelöscht – Inspektion: pct enter ${CT_ID}"
    info "Aufräumen: pct stop ${CT_ID} && pct destroy ${CT_ID} --purge"
  fi
  info "Vollständiges Log: ${LOG_FILE}"
  info "Erneut mit vollem Trace: ${ONE_LINER} --debug"
  exit "$ec"
}

# ── Hilfe ───────────────────────────────────────────────────────────────────
print_help() {
  cat <<EOF
${APP_NAME} – Proxmox-VE-Installer v${INSTALLER_VERSION}

Ein LXC bündelt: Tor-Onion-Gateway, Vaultwarden, PrivateBin, SearXNG (über Tor),
FreshRSS, Linkding, Snowflake-Proxy (optional) und ein Status-Panel (Port ${PANEL_PORT}).

Aufruf (auf dem Proxmox-Host als root):
  bash -c "\$(wget -qLO - ${RAW_BASE}/install/onionhafen.sh)" [Optionen]

Optionen:
  --id <CTID>          Container-ID (Default: nächste freie ID)
  --hostname <Name>    Container-Hostname (Default: ${APP_SLUG})
  --storage <Name>     Storage für rootfs (Default: automatisch, Thin-Pool zuerst)
  --rootfs <GB>        Disk-Größe in GB (Default: ${CT_ROOTFS})
  --cores <N>          vCPU-Kerne (Default: ${CT_CORES})
  --memory <MB>        RAM in MB (Default: ${CT_MEMORY})
  --swap <MB>          Swap in MB (Default: ${CT_SWAP})
  --bridge <br>        Netzwerk-Bridge (Default: ${CT_BRIDGE})
  --ip <CIDR|dhcp>     Statische IP (z. B. 10.0.0.50/24) oder dhcp (Default)
  --gateway <IP>       Gateway (nur bei statischer IP)
  --password <PW>      Root-Passwort des Containers (Default: generiert)
  --port <Port>        Panel-Port (Default: ${PANEL_PORT}, 1024–65535)
  --tz <Zeitzone>      Zeitzone (Default: ${TZ_NAME})
  --no-snowflake       Snowflake-Proxy deaktivieren (Default: aktiv)
  --snowflake          Snowflake-Proxy aktivieren
  --update             Bestehende Installation aktualisieren (Images, Code, Panel)
  --status             Status, Onion-Adressen und URLs anzeigen
  --uninstall          Container stoppen und löschen
  --force              Vorhandenen OnionHafen-Container löschen und neu anlegen
  --non-interactive    Keine Rückfragen (Env-Variablen/Defaults verwenden)
  --yes|-y             Rückfragen automatisch mit Ja beantworten
  --debug              Voller bash-x-Trace
  -h, --help           Diese Hilfe

Umgebungsvariablen: CTID CT_HOSTNAME CT_STORAGE/STORAGE CT_ROOTFS/DISK CT_CORES/CPU
  CT_MEMORY/RAM CT_SWAP CT_BRIDGE/BRIDGE CT_IP/STATIC_IP CT_GATEWAY/GATEWAY
  CT_PASSWORD PANEL_PORT PORT SNOWFLAKE_ENABLED TZ_NAME
EOF
}

# ── Host-Hilfsfunktionen ───────────────────────────────────────────────────
require_root() {
  [[ ${EUID:-$(id -u)} -eq 0 ]] || die "Bitte als root auf dem Proxmox-Host ausführen (Proxmox-Shell oder sudo -i)."
  command -v pct >/dev/null 2>&1 || die "pct nicht gefunden – läuft das auf einem Proxmox-VE-Host?"
}

find_free_id() {
  local id=""
  id=$(pvesh get /cluster/nextid --output-format json 2>/dev/null | tr -d '"' || true)
  if [[ "$id" =~ ^[0-9]+$ ]] && ! pct status "$id" &>/dev/null \
     && ! { command -v qm >/dev/null 2>&1 && qm status "$id" &>/dev/null; }; then
    echo "$id"
    return 0
  fi
  id=$ID_SCAN_START
  while pct status "$id" &>/dev/null || { command -v qm >/dev/null 2>&1 && qm status "$id" &>/dev/null; }; do
    id=$((id + 1))
  done
  echo "$id"
}

find_ct_id_by_hostname() {
  pct list 2>/dev/null | awk -v h="$CT_HOSTNAME" 'NR>1 && $NF==h {print $1; exit}'
}

ct_is_running() {
  pct status "$1" 2>/dev/null | grep -q 'status: running'
}

ensure_ct_running() {
  local id="$1"
  ct_is_running "$id" && return 0
  info "Container ${id} läuft nicht – starte ihn ..."
  pct start "$id" >/dev/null || die "Container ${id} konnte nicht gestartet werden.\n  pct start ${id}"
  wait_for_ct_network "$id"
}

get_ct_ip() {
  local id="$1" ip=""
  ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
  if [[ ! "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    ip=$(pct config "$id" 2>/dev/null | sed -n 's/^net0:.*ip=\([0-9.]*\)\/.*/\1/p' | head -1 || true)
  fi
  if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
    echo "$ip"
  fi
}

wait_for_ct_network() {
  local id="$1" ip="" tries=0
  info "Warte auf Netzwerk im Container ${id} ..."
  while true; do
    ip=$(pct exec "$id" -- hostname -I 2>/dev/null | awk '{print $1}' || true)
    if [[ "$ip" =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ ]]; then
      CT_IP_ACTUAL="$ip"
      ok "Container-IP: ${ip}"
      return 0
    fi
    tries=$((tries + 1))
    if (( tries >= 90 )); then
      err "Container ${id} hat nach 90 s keine IPv4 bekommen."
      pct exec "$id" -- ip -4 addr 2>/dev/null | sed 's/^/    /' || true
      die "Netzwerk/Bridge ${CT_BRIDGE} prüfen."
    fi
    sleep 1
  done
}

verify_ct_dns() {
  local id="$1" okc=0 tries=0
  info "Prüfe DNS im Container (3×) ..."
  while true; do
    if pct exec "$id" -- getent hosts deb.debian.org >/dev/null 2>&1; then
      okc=$((okc + 1))
      (( okc >= 3 )) && { ok "DNS funktioniert."; return 0; }
    else
      okc=0
    fi
    tries=$((tries + 1))
    (( tries >= 6 )) && break
    sleep 2
  done
  local host_ns ns_list
  host_ns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -1 || true)
  ns_list="${host_ns:+$host_ns }1.1.1.1 9.9.9.9"
  warn "DNS im Container instabil – Fallback-Nameserver: ${ns_list}"
  pct exec "$id" -- sh -c "mkdir -p /etc/dhcp/dhclient-enter-hooks.d && printf 'make_resolv_conf() { :; }\n' > /etc/dhcp/dhclient-enter-hooks.d/no-dns && printf 'nameserver %s\n' ${ns_list} > /etc/resolv.conf"
  if pct exec "$id" -- getent hosts deb.debian.org >/dev/null 2>&1; then
    ok "DNS-Fallback aktiv."
    return 0
  fi
  die "DNS im Container weiterhin ohne Funktion (Port 53 ausgehend erlauben?)."
}

host_arch() {
  case "$(uname -m 2>/dev/null || echo unbekannt)" in
    x86_64)        echo "amd64" ;;
    aarch64|arm64) echo "arm64" ;;
    *)             echo "" ;;
  esac
}

verify_ct_started() {
  local id="$1" state out
  state=$(pct status "$id" 2>/dev/null | awk '{print $2}' || true)
  if [[ "$state" == "running" ]]; then
    ok "Container ${id} läuft."
    return 0
  fi
  warn "Container ${id} läuft nicht (Status: ${state:-unbekannt}) – Startversuch ..."
  out=$(pct start "$id" 2>&1 || true)
  sleep 2
  if ct_is_running "$id"; then
    warn "Container läuft nach manuellem pct start (pct create --start hatte nicht gegriffen)."
    return 0
  fi
  {
    echo "pct start sagte:"
    printf '%s\n' "$out" | sed 's/^/    /'
  } >&2
  die "Container ${id} startet nicht.\n  Häufigste Ursache: Template passt nicht zur Architektur ($(uname -m) → $(host_arch || echo unbekannt)).\n  Aufräumen: pct destroy ${id} --purge\n  Manuell: pct start ${id} && journalctl -u pveproxy -n 50"
}

select_storage() {
  if [[ -n "$CT_STORAGE" ]]; then
    if command -v pvesm >/dev/null 2>&1; then
      pvesm status --content rootdir 2>/dev/null | awk 'NR>1 {print $1}' | grep -qx "$CT_STORAGE" \
        || die "Storage '${CT_STORAGE}' existiert nicht oder unterstützt kein rootdir.\n  Verfügbar: pvesm status --content rootdir"
    fi
    return 0
  fi
  # pvesm status: Name Type Status Total Used Available [%]; PVE 9 druckt KiB (Header enthält KiB).
  local -a rows=()
  if command -v pvesm >/dev/null 2>&1; then
    mapfile -t rows < <(pvesm status --content rootdir 2>/dev/null | LC_ALL=C awk '
      NR==1 { kib = ($0 ~ /KiB/) ? 1 : 0; next }
      $3 != "active" { next }
      {
        nf = NF
        if ($nf ~ /%$/) nf--
        if (nf < 4) next
        v = $nf + 0
        gb = kib ? v / 1048576 : v / 1073741824
        printf "%s %s %.1f\n", $1, $2, gb
      }')
  fi
  local thin_q="" thin_q_gb="" other_q="" other_q_gb=""
  local thin_any="" thin_any_gb="" best="" best_gb=""
  local row name type avail
  for row in "${rows[@]}"; do
    read -r name type avail <<< "$row"
    case "$type" in
      lvmthin|zfspool|btrfs)
        [[ -z "$thin_any" ]] && { thin_any="$name"; thin_any_gb="$avail"; } ;;
    esac
    if [[ -z "$best" ]] || awk -v a="$avail" -v b="$best_gb" 'BEGIN { exit !(a > b) }'; then
      best="$name"; best_gb="$avail"
    fi
    if ! awk -v a="$avail" -v need="$CT_ROOTFS" 'BEGIN { exit !(a >= need) }'; then
      continue
    fi
    case "$type" in
      lvmthin|zfspool|btrfs)
        [[ -z "$thin_q" ]] && { thin_q="$name"; thin_q_gb="$avail"; } ;;
      dir|lvm)
        [[ -z "$other_q" ]] && { other_q="$name"; other_q_gb="$avail"; } ;;
    esac
  done
  if [[ -n "$thin_q" ]]; then
    CT_STORAGE="$thin_q"
    ok "Storage: ${CT_STORAGE} (Thin-Pool, ${thin_q_gb} GB frei)"
  elif [[ -n "$other_q" ]]; then
    CT_STORAGE="$other_q"
    if [[ -n "$thin_any" ]]; then
      warn "Thin-Pool '${thin_any}' hat nur ${thin_any_gb} GB frei (< ${CT_ROOTFS} GB) – nutze '${CT_STORAGE}' (${other_q_gb} GB frei)."
    else
      ok "Storage: ${CT_STORAGE} (${other_q_gb} GB frei)"
    fi
  elif [[ -n "$best" ]]; then
    CT_STORAGE="$best"
    warn "Kein Storage hat ${CT_ROOTFS} GB frei – nutze '${CT_STORAGE}' mit ${best_gb} GB frei (Platz beobachten oder --rootfs kleiner)."
  else
    CT_STORAGE="local-lvm"
    warn "Storage nicht ermittelbar – Fallback 'local-lvm'."
  fi
}

ensure_template() {
  local arch template="" t_arch
  arch=$(host_arch)
  [[ -n "$arch" ]] || die "Host-Architektur $(uname -m) wird nicht unterstützt (amd64/arm64 erwartet)."
  template=$(pveam list local 2>/dev/null | awk '{print $1}' \
    | grep -o "debian-1[23]-standard[^ ]*_${arch}\.tar[^ ]*" | sort -rV | head -1 || true)
  if [[ -z "$template" ]]; then
    info "Lade Debian-Template (${arch}) ..."
    pveam update >/dev/null 2>&1 || true
    template=$(pveam available --section system 2>/dev/null \
      | grep -o "debian-1[23]-standard[^ ]*_${arch}\.tar[^ ]*" | sort -rV | head -1 || true)
    [[ -n "$template" ]] || die "Kein debian-12/13-standard-Template für ${arch} gefunden (pveam available leer?)."
    pveam download local "$template" >/dev/null 2>&1 || true
    template=$(pveam list local 2>/dev/null | awk '{print $1}' \
      | grep -o "debian-1[23]-standard[^ ]*_${arch}\.tar[^ ]*" | sort -rV | head -1 || true)
  fi
  [[ -n "$template" ]] || die "Template wurde nicht in 'local' gefunden."
  t_arch="${template%.tar*}"; t_arch="${t_arch##*_}"
  [[ "$t_arch" == "$arch" ]] || die "Template '${template}' passt nicht zur Host-Architektur (${arch})."
  TEMPLATE_VOLID="local:vztmpl/${template}"
  ok "Template: ${TEMPLATE_VOLID}"
}

# ── Argumente ───────────────────────────────────────────────────────────────
parse_args() {
  # Grube (bash -c): `bash -c "$(wget …)" --id 5` belegt das erste Argument nach
  # dem Script-String mit $0. Beginnt $0 mit "-", holen wir es als Option zurück.
  local args=("$@")
  if [[ "$0" == -* && "$0" != "--" ]]; then
    args=("$0" "${args[@]}")
  fi
  local j=0
  while [[ $j -lt ${#args[@]} ]]; do
    case "${args[$j]}" in
      --id|--ctid|--hostname|--storage|--rootfs|--cores|--memory|--swap|--bridge|--ip|--gateway|--password|--port|--tz)
        if [[ $((j + 1)) -ge ${#args[@]} || "${args[$((j + 1))]}" == --* ]]; then
          die "Option ${args[$j]} braucht einen Wert (${args[$j]} <Wert>)"
        fi
        ;;
    esac
    j=$((j + 1))
  done

  local i=0 arg
  while [[ $i -lt ${#args[@]} ]]; do
    arg="${args[$i]}"
    case "$arg" in
      --id|--ctid)      CT_ID="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --hostname)       CT_HOSTNAME="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --storage)        CT_STORAGE="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --rootfs)         CT_ROOTFS="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --cores)          CT_CORES="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --memory)         CT_MEMORY="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --swap)           CT_SWAP="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --bridge)         CT_BRIDGE="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --ip)             CT_IP_CONFIG="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --gateway)        CT_GATEWAY="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --password)       CT_PASSWORD="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --port)           PANEL_PORT="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --tz)             TZ_NAME="${args[$((i + 1))]:-}"; i=$((i + 2)) ;;
      --no-snowflake)   SNOWFLAKE_ENABLED=0; i=$((i + 1)) ;;
      --snowflake)      SNOWFLAKE_ENABLED=1; i=$((i + 1)) ;;
      --non-interactive|--yes|-y) NON_INTERACTIVE=1; i=$((i + 1)) ;;
      --force)          FORCE_RECREATE=1; i=$((i + 1)) ;;
      --update)         ACTION=update; i=$((i + 1)) ;;
      --uninstall)      ACTION=uninstall; i=$((i + 1)) ;;
      --status)         ACTION=status; i=$((i + 1)) ;;
      --debug|-x)       DEBUG=1; i=$((i + 1)) ;;
      --help|-h)        print_help; exit 0 ;;
      --)               i=$((i + 1)) ;;
      *) die "Unbekannte Option: ${arg}  (--help zeigt alle Optionen)" ;;
    esac
  done
}

validate_settings() {
  [[ "$PANEL_PORT" =~ ^[0-9]+$ ]] && (( PANEL_PORT >= 1024 && PANEL_PORT <= 65535 )) \
    || die "Ungültiger Panel-Port: '${PANEL_PORT}' (1024–65535 erwartet)."
  [[ "$CT_ROOTFS" =~ ^[0-9]+$ ]] && (( CT_ROOTFS >= 8 )) \
    || die "Ungültige Disk-Größe: '${CT_ROOTFS}' GB (>= 8 GB für das Stack-Image erwartet)."
  [[ "$CT_CORES" =~ ^[0-9]+$ ]] && (( CT_CORES >= 1 && CT_CORES <= 64 )) \
    || die "Ungültige CPU-Zahl: '${CT_CORES}' (1–64)."
  [[ "$CT_MEMORY" =~ ^[0-9]+$ ]] && (( CT_MEMORY >= 2048 )) \
    || die "Ungültiger RAM: '${CT_MEMORY}' MB (>= 2048 empfohlen; Default 4096)."
  [[ "$CT_SWAP" =~ ^[0-9]+$ ]] && (( CT_SWAP >= 0 )) || die "Ungültiger Swap: '${CT_SWAP}' MB."
  [[ "$CT_HOSTNAME" =~ ^[a-z0-9][a-z0-9-]{0,30}$ ]] || die "Ungültiger Hostname: '${CT_HOSTNAME}' (lowercase, [a-z0-9-])."
  [[ "$CT_BRIDGE" =~ ^[A-Za-z0-9._-]+$ ]] || die "Ungültige Bridge: '${CT_BRIDGE}'."
  [[ "$TZ_NAME" =~ ^[A-Za-z0-9_+.-]+(/[A-Za-z0-9_+.-]+)*$ ]] || die "Ungültige Zeitzone: '${TZ_NAME}'."
  [[ "$SNOWFLAKE_ENABLED" == "0" || "$SNOWFLAKE_ENABLED" == "1" ]] || die "SNOWFLAKE_ENABLED muss 0 oder 1 sein."
  if [[ "$CT_IP_CONFIG" != "dhcp" ]]; then
    [[ "$CT_IP_CONFIG" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}/[0-9]{1,2}$ ]] \
      || die "Ungültige statische IP: '${CT_IP_CONFIG}' (CIDR erwartet, z. B. 10.0.0.50/24, oder 'dhcp')."
    [[ -n "$CT_GATEWAY" ]] || die "Bei statischer IP wird --gateway benötigt (z. B. --gateway 10.0.0.1)."
    [[ "$CT_GATEWAY" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || die "Ungültiges Gateway: '${CT_GATEWAY}'."
  fi
  if [[ -n "$CT_ID" ]]; then
    [[ "$CT_ID" =~ ^[0-9]+$ ]] && (( CT_ID >= 100 && CT_ID <= 999999999 )) \
      || die "Ungültige Container-ID: '${CT_ID}' (100–999999999 erwartet)."
  fi
}

detect_interactive() {
  if (( NON_INTERACTIVE == 0 )) && [[ -t 0 && -t 1 ]]; then
    INTERACTIVE=1
  else
    INTERACTIVE=0
  fi
}

ask_value() { # prompt default varname
  local prompt="$1" default="$2" __var="$3" answer=""
  if (( INTERACTIVE == 0 )); then
    printf -v "$__var" '%s' "$default"
    return 0
  fi
  if [[ -n "$default" ]]; then
    read -erp "${prompt} [${default}]: " answer
  else
    read -erp "${prompt}: " answer
  fi
  printf -v "$__var" '%s' "${answer:-$default}"
}

ask_yes_no() { # prompt default(y|n)
  local prompt="$1" default="${2:-n}" answer="" hint="[j/N]"
  if (( INTERACTIVE == 0 )); then
    [[ "$default" == "y" || "$default" == "j" ]]
    return
  fi
  if [[ "$default" == "y" || "$default" == "j" ]]; then
    hint="[J/n]"
  fi
  read -r -p "${prompt} ${hint}: " answer
  answer="${answer:-$default}"
  [[ "$answer" =~ ^[jJyY]$ ]]
}

prompt_ct_settings() {
  (( INTERACTIVE == 1 )) || return 0
  local default_id="$1" input
  ask_value "Container-ID" "$default_id" input
  while true; do
    if [[ "$input" =~ ^[0-9]+$ ]] && (( input >= 100 && input <= 999999999 )); then
      if pct status "$input" &>/dev/null || { command -v qm >/dev/null 2>&1 && qm status "$input" &>/dev/null; }; then
        warn "ID ${input} ist bereits belegt."
      else
        CT_ID="$input"
        break
      fi
    else
      warn "Ungültige ID: ${input}"
    fi
    ask_value "Container-ID" "$default_id" input
  done
  ask_value "CPU-Kerne" "$CT_CORES" CT_CORES
  ask_value "RAM in MB" "$CT_MEMORY" CT_MEMORY
  ask_value "Disk in GB" "$CT_ROOTFS" CT_ROOTFS
  ask_value "Statische IP (CIDR, leer = DHCP)" "$([[ "$CT_IP_CONFIG" == "dhcp" ]] && echo "" || echo "$CT_IP_CONFIG")" CT_IP_CONFIG
  [[ -z "$CT_IP_CONFIG" ]] && CT_IP_CONFIG="dhcp"
  if [[ "$CT_IP_CONFIG" != "dhcp" ]]; then
    ask_value "Gateway" "$CT_GATEWAY" CT_GATEWAY
  fi
  if ask_yes_no "Snowflake-Proxy aktivieren (hilft Zensurbetroffenen, nutzt etwas Bandbreite)?" "j"; then
    SNOWFLAKE_ENABLED=1
  else
    SNOWFLAKE_ENABLED=0
  fi
  ask_value "Root-Passwort des Containers (leer = generieren)" "" CT_PASSWORD
  [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(openssl rand -base64 12)
}

# ── Inner-Script & Quellen ──────────────────────────────────────────────────
fetch_inner() {
  local dest="$1"
  if [[ -n "${ONIONHAFEN_ASSET_DIR:-}" && -f "${ONIONHAFEN_ASSET_DIR}/onionhafen-inner.sh" ]]; then
    cp "${ONIONHAFEN_ASSET_DIR}/onionhafen-inner.sh" "$dest"
  elif [[ -n "$SCRIPT_DIR" && -f "${SCRIPT_DIR}/onionhafen-inner.sh" ]]; then
    cp "${SCRIPT_DIR}/onionhafen-inner.sh" "$dest"
  else
    info "Lade In-Container-Setup von ${INNER_URL} ..."
    curl -fsSL --retry 3 --connect-timeout 15 "$INNER_URL" -o "$dest" \
      || die "In-Container-Setup nicht ladbar: ${INNER_URL}"
  fi
  grep -q 'ONIONHAFEN-INNER-VERSION' "$dest" || die "Inner-Script ungültig (Marker fehlt): ${dest}"
  chmod +x "$dest"
}

prepare_source() {
  SOURCE_LOCAL_TARBALL=""
  if [[ -n "${ONIONHAFEN_SOURCE_TARBALL:-}" && -f "${ONIONHAFEN_SOURCE_TARBALL}" ]]; then
    SOURCE_LOCAL_TARBALL="$ONIONHAFEN_SOURCE_TARBALL"
    return 0
  fi
  if [[ -n "$SCRIPT_DIR" && -f "${SCRIPT_DIR}/../app/main.py" && -f "${SCRIPT_DIR}/../deploy/docker-compose.yml" ]]; then
    local repo stage
    repo=$(cd "${SCRIPT_DIR}/.." && pwd)
    stage="${TMP_DIR}/src/OnionServer"
    mkdir -p "$stage"
    cp -a "${repo}/app" "${stage}/app"
    cp -a "${repo}/deploy" "${stage}/deploy"
    rm -rf "${stage}/app/__pycache__" "${stage}/app/tests"
    SOURCE_LOCAL_TARBALL="${TMP_DIR}/onionhafen-source.tgz"
    tar -czf "$SOURCE_LOCAL_TARBALL" -C "${TMP_DIR}/src" OnionServer
    info "Lokales Quell-Archiv vorbereitet ($(du -h "$SOURCE_LOCAL_TARBALL" | awk '{print $1}'))."
  fi
}

prepare_and_run_inner() {
  local ct_id="$1" mode="$2"
  local host_dns
  host_dns=$(grep -h '^nameserver' /etc/resolv.conf 2>/dev/null | awk '{print $2}' | grep -v '^127\.' | head -1 || true)
  [[ -n "$host_dns" ]] || host_dns="1.1.1.1"

  fetch_inner "${TMP_DIR}/onionhafen-inner.sh"
  prepare_source

  cat > "${TMP_DIR}/onionhafen-install.conf" <<EOF
MODE=$(printf '%q' "$mode")
PANEL_PORT=$(printf '%q' "$PANEL_PORT")
SNOWFLAKE_ENABLED=$(printf '%q' "$SNOWFLAKE_ENABLED")
TZ_NAME=$(printf '%q' "$TZ_NAME")
SOURCE_TARBALL_URL=$(printf '%q' "$SOURCE_TARBALL_URL")
EOF

  info "Kopiere Inner-Setup in Container ${ct_id} ..."
  pct push "$ct_id" "${TMP_DIR}/onionhafen-inner.sh" /root/onionhafen-inner.sh --perms 0700
  pct push "$ct_id" "${TMP_DIR}/onionhafen-install.conf" /root/onionhafen-install.conf --perms 0600
  if [[ -n "$SOURCE_LOCAL_TARBALL" ]]; then
    pct push "$ct_id" "$SOURCE_LOCAL_TARBALL" /root/onionhafen-source.tgz --perms 0600
  else
    pct exec "$ct_id" -- rm -f /root/onionhafen-source.tgz >/dev/null 2>&1 || true
  fi

  info "Starte In-Container-Setup (Mode: ${mode}) ..."
  if ! pct exec "$ct_id" -- env \
      MODE="$mode" PANEL_PORT="$PANEL_PORT" SNOWFLAKE_ENABLED="$SNOWFLAKE_ENABLED" \
      TZ_NAME="$TZ_NAME" HOST_DNS="$host_dns" SOURCE_TARBALL_URL="$SOURCE_TARBALL_URL" \
      bash -c 'set -o pipefail; source /root/onionhafen-install.conf; bash /root/onionhafen-inner.sh 2>&1 | tee /var/log/onionhafen-setup.log'; then
    err "In-Container-Setup fehlgeschlagen – Details oben."
    info "Setup-Log: pct exec ${ct_id} -- tail -n 100 /var/log/onionhafen-setup.log"
    return 1
  fi
}

# ── Verifikation ────────────────────────────────────────────────────────────
get_onion_host() { # CTID SERVICE
  pct exec "$1" -- sh -c "cat /var/lib/tor/onion/$2/hostname 2>/dev/null || true" 2>/dev/null | tr -d '\r\n'
}

verify_installation() {
  local ct_id="$1" i code host_code
  header "✅ Verifikation"

  ct_is_running "$ct_id" || die "Container ${ct_id} läuft nicht."
  ok "Container ${ct_id} läuft."

  for i in $(seq 1 30); do
    if pct exec "$ct_id" -- systemctl is-active --quiet onionhafen-panel 2>/dev/null; then
      break
    fi
    sleep 1
  done
  pct exec "$ct_id" -- systemctl is-active --quiet onionhafen-panel 2>/dev/null \
    || { pct exec "$ct_id" -- systemctl status onionhafen-panel --no-pager -l || true; pct exec "$ct_id" -- journalctl -u onionhafen-panel -n 50 --no-pager || true; die "Panel-Service läuft nicht."; }
  ok "Panel-Service läuft."

  if pct exec "$ct_id" -- systemctl is-active --quiet tor@default 2>/dev/null; then
    ok "Tor-Instanz (tor@default) läuft."
  elif pct exec "$ct_id" -- systemctl is-active --quiet tor 2>/dev/null; then
    ok "Tor-Service läuft."
  else
    pct exec "$ct_id" -- journalctl -u tor@default -u tor -n 50 --no-pager || true
    die "Tor-Service läuft nicht."
  fi
  if pct exec "$ct_id" -- sh -c "journalctl -u tor@default --since '10 minutes ago' --no-pager 2>/dev/null | grep -q 'Bootstrapped 100%'" 2>/dev/null; then
    ok "Tor: Bootstrapped 100% (Circuit steht)."
  else
    warn "Tor ist noch nicht zu 100% gebootstrappt – Egress-Firewall/Netz blockiert evtl. Tor-Relays."
    warn "Onion-Adressen sind da, aber erst nach Bootstrap erreichbar; SearXNG braucht den Tor-Circuit."
  fi

  # Onion-Adressen vorhanden & für den Panel-User lesbar?
  local sid missing="" onion_ok=1
  for sid in panel vaultwarden privatebin searxng freshrss linkding; do
    if [[ -z "$(get_onion_host "$ct_id" "$sid")" ]]; then
      missing="${missing} ${sid}"; onion_ok=0
    fi
  done
  if (( onion_ok == 0 )); then
    pct exec "$ct_id" -- journalctl -u tor -n 30 --no-pager || true
    die "Tor-Onion-Adressen fehlen:${missing}"
  fi
  ok "6/6 Onion-Adressen vorhanden."
  if pct exec "$ct_id" -- runuser -u onionhafen -- sh -c 'cat /var/lib/tor/onion/panel/hostname >/dev/null' 2>/dev/null; then
    ok "Panel-User kann die Onion-Hostnamen lesen (Gruppe debian-tor)."
  else
    pct exec "$ct_id" -- sh -c 'ls -ld /var/lib/tor /var/lib/tor/onion /var/lib/tor/onion/panel 2>&1; ls -l /var/lib/tor/onion/panel/hostname 2>&1; id onionhafen' | sed 's/^/    /' || true
    die "Panel-User (onionhafen) kann die Onion-Hostnamen nicht lesen – HiddenServiceDirGroupReadable/Rechte prüfen."
  fi

  # Kern-Container müssen laufen
  local svc
  for svc in vaultwarden privatebin searxng freshrss linkding; do
    if pct exec "$ct_id" -- sh -c "docker ps --filter label=com.docker.compose.project=onionhafen --filter label=com.docker.compose.service=${svc} --filter status=running --format '{{.Names}}' | grep -q ." 2>/dev/null; then
      ok "Container ${svc} läuft."
    else
      pct exec "$ct_id" -- docker ps -a --filter label=com.docker.compose.project=onionhafen || true
      pct exec "$ct_id" -- docker compose --project-directory /opt/onionhafen -f /opt/onionhafen/docker-compose.yml logs --tail 30 "$svc" || true
      die "Dienste-Container '${svc}' läuft nicht."
    fi
  done
  if [[ "$SNOWFLAKE_ENABLED" == "1" ]]; then
    if pct exec "$ct_id" -- sh -c "docker ps --filter label=com.docker.compose.project=onionhafen --filter label=com.docker.compose.service=snowflake --filter status=running --format '{{.Names}}' | grep -q ." 2>/dev/null; then
      ok "Snowflake-Proxy läuft."
    else
      warn "Snowflake-Proxy läuft nicht (optional – Internet/UDP im Container prüfen)."
    fi
  fi

  CT_IP_ACTUAL=$(get_ct_ip "$ct_id")
  [[ -n "$CT_IP_ACTUAL" ]] || die "Container-IP nicht ermittelbar."
  info "Container-IP: ${CT_IP_ACTUAL}"

  # Health-Checks vom Host (mit Wartezeit)
  local deadline=$((SECONDS + 90))
  while (( SECONDS < deadline )); do
    host_code=$(curl -s -o /dev/null --max-time 4 -w '%{http_code}' "http://${CT_IP_ACTUAL}:${PANEL_PORT}/health" || true)
    [[ "$host_code" == "200" ]] && break
    sleep 2
  done
  if [[ "$host_code" == "200" ]]; then
    ok "Panel-Health vom Host: HTTP 200 (http://${CT_IP_ACTUAL}:${PANEL_PORT}/health)"
  else
    die "Panel vom Host nicht erreichbar (HTTP ${host_code:-000} auf http://${CT_IP_ACTUAL}:${PANEL_PORT}/health)."
  fi

  local check_list=("8200:/alive:vaultwarden" "8201:/:privatebin" "8202:/healthz:searxng" "8203:/:freshrss" "8204:/health:linkding")
  for item in "${check_list[@]}"; do
    IFS=: read -r code path svc <<< "$item"
    local svc_code=""
    deadline=$((SECONDS + 60))
    while (( SECONDS < deadline )); do
      svc_code=$(curl -sL -o /dev/null --max-time 4 -w '%{http_code}' "http://${CT_IP_ACTUAL}:${code}${path}" || true)
      [[ "$svc_code" == "200" ]] && break
      sleep 2
    done
    if [[ "$svc_code" == "200" ]]; then
      ok "${svc} vom Host: HTTP 200 (Port ${code}${path})"
    else
      pct exec "$ct_id" -- docker compose --project-directory /opt/onionhafen -f /opt/onionhafen/docker-compose.yml logs --tail 25 "$svc" || true
      die "${svc} vom Host nicht erreichbar (HTTP ${svc_code:-000} auf Port ${code}${path})."
    fi
  done
}

# ── Zusammenfassung ─────────────────────────────────────────────────────────
print_summary() {
  local ct_id="$1" ip s host cfg_cores cfg_mem cfg_size cfg_host
  ip="${CT_IP_ACTUAL:-$(get_ct_ip "$ct_id")}"
  cfg_cores=$(pct config "$ct_id" 2>/dev/null | awk -F': ' '/^cores:/{print $2}' || true)
  cfg_mem=$(pct config "$ct_id" 2>/dev/null | awk -F': ' '/^memory:/{print $2}' || true)
  cfg_size=$(pct config "$ct_id" 2>/dev/null | sed -n 's/^rootfs:.*size=\([0-9]*\)G.*/\1/p' || true)
  cfg_host=$(pct config "$ct_id" 2>/dev/null | awk -F': ' '/^hostname:/{print $2}' || true)
  printf '\n'
  header "🧅 ${APP_NAME} ist bereit"
  printf '  Panel (LAN)  : %shttp://%s:%s%s\n' "$CY" "$ip" "$PANEL_PORT" "$NC"
  for s in panel vaultwarden privatebin searxng freshrss linkding; do
    host=$(get_onion_host "$ct_id" "$s")
    [[ -n "$host" ]] && printf '  %-12s : %shttp://%s%s\n' "${s}" "$GN" "$host" "$NC"
  done
  printf '  Snowflake    : %s\n' "$([[ "$SNOWFLAKE_ENABLED" == "1" ]] && echo "aktiv" || echo "aus")"
  printf '  Container    : CT %s (%s), %s vCPU, %s MB RAM, %s GB Disk\n' "$ct_id" "${cfg_host:-$CT_HOSTNAME}" "${cfg_cores:-$CT_CORES}" "${cfg_mem:-$CT_MEMORY}" "${cfg_size:-$CT_ROOTFS}"
  if [[ -n "$CT_PASSWORD" ]]; then
    printf '  Root-Passwort: %s (wird nur hier angezeigt – danach ändern)\n' "$CT_PASSWORD"
  else
    printf '  Root-Passwort: (unverändert – wird nur bei der Erstinstallation angezeigt)\n'
  fi
  printf '\n  Zugangsdaten (FreshRSS/Linkding/Vaultwarden-Admin-Token):\n'
  pct exec "$ct_id" -- cat /root/onionhafen-credentials.txt 2>/dev/null | sed 's/^/    /' || true
  printf '\n  Konsole      : pct enter %s\n' "$ct_id"
  printf '  Status       : %s --status\n' "$ONE_LINER"
  printf '  Update       : %s --update\n' "$ONE_LINER"
  printf '  Deinstall    : %s --uninstall\n' "$ONE_LINER"
  printf '  Hinweis      : Dienste sind im LAN und über Tor erreichbar – keinen Port im Router ins Internet öffnen!\n'
}

# ── Install / Update / Uninstall / Status ───────────────────────────────────
do_install() {
  header "🧅 Installiere ${APP_NAME} (LXC)"
  info "Installer-Version: v${INSTALLER_VERSION}"

  local default_id existing
  default_id=$(find_free_id)
  existing=$(find_ct_id_by_hostname || true)
  if [[ -n "$existing" ]]; then
    if (( FORCE_RECREATE == 1 )); then
      warn "Container ${existing} (${CT_HOSTNAME}) existiert – --force: stoppe und lösche ihn."
      warn "ALLE Daten (Passwörter, Feeds, Lesezeichen) gehen verloren!"
      pct stop "$existing" >/dev/null 2>&1 || true
      pct destroy "$existing" --purge
      existing=""
    elif (( INTERACTIVE == 1 )) && ask_yes_no "Container ${existing} (${CT_HOSTNAME}) existiert bereits – Update durchführen?" "j"; then
      CT_ID="$existing"
      ACTION=update
      do_update
      return 0
    else
      die "Container ${existing} mit Hostname '${CT_HOSTNAME}' existiert bereits.\n  Update:  ${ONE_LINER} --update\n  Neu aufsetzen:  ${ONE_LINER} --force"
    fi
  fi
  if [[ -z "$existing" && -n "$CT_ID" ]] && { pct status "$CT_ID" &>/dev/null || { command -v qm >/dev/null 2>&1 && qm status "$CT_ID" &>/dev/null; }; }; then
    die "ID ${CT_ID} ist bereits belegt (CT oder VM). Andere ID mit --id wählen."
  fi

  if (( INTERACTIVE == 1 )); then
    prompt_ct_settings "$default_id"
  elif [[ -z "$CT_ID" ]]; then
    CT_ID="$default_id"
  fi
  validate_settings
  [[ -n "$CT_PASSWORD" ]] || CT_PASSWORD=$(openssl rand -base64 12)

  header "🧱 Template & Storage"
  ensure_template
  select_storage

  if [[ -z "$CT_ID" ]]; then
    CT_ID=$(find_free_id)
  fi
  validate_settings
  if pct status "$CT_ID" &>/dev/null || { command -v qm >/dev/null 2>&1 && qm status "$CT_ID" &>/dev/null; }; then
    die "ID ${CT_ID} ist bereits belegt (CT oder VM)."
  fi

  header "🚀 Erzeuge Container ${CT_ID} (${CT_HOSTNAME})"
  local net0="name=eth0,bridge=${CT_BRIDGE}"
  if [[ "$CT_IP_CONFIG" == "dhcp" ]]; then
    net0+=",ip=dhcp"
  else
    net0+=",ip=${CT_IP_CONFIG},gw=${CT_GATEWAY}"
  fi
  pct create "$CT_ID" "$TEMPLATE_VOLID" \
    --hostname "$CT_HOSTNAME" \
    --cores "$CT_CORES" \
    --memory "$CT_MEMORY" \
    --swap "$CT_SWAP" \
    --rootfs "${CT_STORAGE}:${CT_ROOTFS}" \
    --net0 "$net0" \
    --unprivileged 1 \
    --features nesting=1,keyctl=1 \
    --onboot 1 \
    --start 1 \
    --description "${APP_NAME} – ${REPO_URL}" \
    --password "$CT_PASSWORD"
  ok "Container ${CT_ID} erstellt."
  verify_ct_started "$CT_ID"
  wait_for_ct_network "$CT_ID"
  verify_ct_dns "$CT_ID"

  header "⚙️  Installiere Privacy-Stack im Container ${CT_ID}"
  prepare_and_run_inner "$CT_ID" "install"
  verify_installation "$CT_ID"
  print_summary "$CT_ID"
}

resolve_existing_ct() {
  if [[ -z "$CT_ID" ]]; then
    CT_ID=$(find_ct_id_by_hostname || true)
  fi
  [[ -n "$CT_ID" ]] || die "Kein Container mit Hostname '${CT_HOSTNAME}' gefunden.\n  Installieren: ${ONE_LINER}"
  pct status "$CT_ID" &>/dev/null || die "Container ${CT_ID} existiert nicht."
}

do_update() {
  header "🔄 Aktualisiere ${APP_NAME}"
  resolve_existing_ct
  ensure_ct_running "$CT_ID"

  # Bestehende Einstellungen aus dem Container lesen (Port, Snowflake)
  local cport csf
  cport=$(pct exec "$CT_ID" -- sh -c "grep -m1 '^PANEL_PORT=' /etc/onionhafen/panel.env 2>/dev/null | cut -d= -f2" 2>/dev/null | tr -d ' \r\n' || true)
  csf=$(pct exec "$CT_ID" -- sh -c "grep -m1 '^ONIONHAFEN_SNOWFLAKE_ENABLED=' /etc/onionhafen/panel.env 2>/dev/null | cut -d= -f2" 2>/dev/null | tr -d ' \r\n' || true)
  [[ "$cport" =~ ^[0-9]+$ ]] && PANEL_PORT="$cport"
  [[ "$csf" == "0" || "$csf" == "1" ]] && SNOWFLAKE_ENABLED="$csf"

  prepare_and_run_inner "$CT_ID" "update"
  verify_installation "$CT_ID"
  print_summary "$CT_ID"
  ok "Update abgeschlossen."
}

do_uninstall() {
  header "🗑️  Deinstalliere ${APP_NAME}"
  resolve_existing_ct
  if (( NON_INTERACTIVE == 0 )); then
    if ! ask_yes_no "Container ${CT_ID} (${CT_HOSTNAME}) wirklich stoppen und löschen? Alle Daten gehen verloren!" "n"; then
      info "Abgebrochen – nichts gelöscht."
      return 0
    fi
  fi
  pct stop "$CT_ID" >/dev/null 2>&1 || true
  pct destroy "$CT_ID" --purge
  ok "Container ${CT_ID} gelöscht (rootfs in ${CT_STORAGE:-Storage} freigegeben)."
}

do_status() {
  header "🔎 ${APP_NAME} – Status"
  resolve_existing_ct
  local state ip host s cport
  state=$(pct status "$CT_ID" 2>/dev/null | awk '{print $2}' || echo unbekannt)
  printf '  Container : CT %s (%s) – %s\n' "$CT_ID" "$CT_HOSTNAME" "$state"
  if [[ "$state" != "running" ]]; then
    info "Container ist gestoppt – Start: pct start ${CT_ID}"
    return 0
  fi
  cport=$(pct exec "$CT_ID" -- sh -c "grep -m1 '^PANEL_PORT=' /etc/onionhafen/panel.env 2>/dev/null | cut -d= -f2" 2>/dev/null | tr -d ' \r\n' || true)
  [[ "$cport" =~ ^[0-9]+$ ]] && PANEL_PORT="$cport"
  ip=$(get_ct_ip "$CT_ID")
  [[ -n "$ip" ]] || ip="<keine IP>"
  printf '  Panel     : http://%s:%s\n' "$ip" "${PANEL_PORT}"
  for s in panel vaultwarden privatebin searxng freshrss linkding; do
    host=$(get_onion_host "$CT_ID" "$s")
    [[ -n "$host" ]] && printf '  %-12s : http://%s\n' "$s" "$host"
  done
  local tor_state=""
  tor_state=$(pct exec "$CT_ID" -- systemctl is-active tor@default 2>/dev/null || true)
  [[ -n "$tor_state" ]] || tor_state=$(pct exec "$CT_ID" -- systemctl is-active tor 2>/dev/null || echo unbekannt)
  printf '  Tor       : %s\n' "$tor_state"
  printf '  Panel-Svc : %s\n' "$(pct exec "$CT_ID" -- systemctl is-active onionhafen-panel 2>/dev/null || echo unbekannt)"
  printf '  Health    : HTTP %s\n' "$(curl -s -o /dev/null --max-time 4 -w '%{http_code}' "http://${ip}:${PANEL_PORT}/health" || echo 000)"
  pct exec "$CT_ID" -- docker ps --filter label=com.docker.compose.project=onionhafen --format '  {{.Names}}: {{.Status}}' 2>/dev/null || true
}

main() {
  parse_args "$@"
  if [[ "${DEBUG:-0}" == "1" ]]; then
    set -x
  fi
  require_root
  # Muss VOR der tee-Umleitung laufen: danach ist stdout keine TTY mehr.
  detect_interactive

  mkdir -p "$(dirname "$LOG_FILE")" 2>/dev/null || true
  # Vollständiges Log mitschneiden (Secrets! Datei wird restriktiv angelegt)
  touch "$LOG_FILE" && chmod 600 "$LOG_FILE"
  exec > >(tee -a "$LOG_FILE") 2>&1
  TMP_DIR=$(mktemp -d /tmp/onionhafen-install.XXXXXX)
  if [[ -f "${BASH_SOURCE[0]:-}" ]]; then
    SCRIPT_DIR=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
  fi

  trap 'on_error $? $LINENO "$BASH_COMMAND"' ERR

  case "$ACTION" in
    install)
      validate_settings
      do_install
      ;;
    update)
      do_update
      ;;
    uninstall)
      do_uninstall
      ;;
    status)
      do_status
      ;;
    *)
      die "Unbekannte Aktion: ${ACTION}"
      ;;
  esac
  trap - ERR
}

main "$@"
