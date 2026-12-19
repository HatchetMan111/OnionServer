#!/usr/bin/env bash
# =============================================================================
#  OnionHafen – In-Container-Setup (läuft INNERHALB des LXC, idempotent)
#  MARKER: ONIONHAFEN-INNER-VERSION 1.0.0
# -----------------------------------------------------------------------------
#  Wird vom Host-Installer (install/onionhafen.sh) per pct push + pct exec
#  gestartet. Modus (install|update) und Einstellungen kommen als Env:
#    MODE PANEL_PORT SNOWFLAKE_ENABLED TZ_NAME HOST_DNS
#    SOURCE_TARBALL_URL LOCAL_TARBALL
#    APP_DIR ETC_DIR SYSTEMD_DIR TOR_CONF_DIR TOR_DIR TORRC_FILE CRED_FILE
# =============================================================================
set -Eeuo pipefail
export DEBIAN_FRONTEND=noninteractive
export LC_ALL=C

trap 'echo "✘ OnionHafen-Setup-Fehler: Exit $? in Zeile $LINENO: $BASH_COMMAND" >&2' ERR

err()  { echo "✘ $*" >&2; }
warn() { echo "⚠ $*" >&2; }
die()  { err "$*"; exit 1; }
info() { echo ">>> $*"; }
ok()   { echo "✔ $*"; }

MODE="${MODE:-install}"
APP_DIR="${APP_DIR:-/opt/onionhafen}"
ETC_DIR="${ETC_DIR:-/etc/onionhafen}"
SYSTEMD_DIR="${SYSTEMD_DIR:-/etc/systemd/system}"
TOR_CONF_DIR="${TOR_CONF_DIR:-/etc/tor/torrc.d}"
TORRC_FILE="${TORRC_FILE:-/etc/tor/torrc}"
TOR_DATA_DIR="${TOR_DATA_DIR:-/var/lib/tor}"
TOR_DIR="${TOR_DIR:-/var/lib/tor/onion}"
TZ_NAME="${TZ_NAME:-Europe/Berlin}"
PANEL_PORT="${PANEL_PORT:-8484}"
SNOWFLAKE_ENABLED="${SNOWFLAKE_ENABLED:-1}"
HOST_DNS="${HOST_DNS:-}"
SOURCE_TARBALL_URL="${SOURCE_TARBALL_URL:-https://codeload.github.com/HatchetMan111/OnionHafen-Proxmox/tar.gz/refs/heads/main}"
LOCAL_TARBALL="${LOCAL_TARBALL:-/root/onionhafen-source.tgz}"
CRED_FILE="${CRED_FILE:-/root/onionhafen-credentials.txt}"
ENV_FILE="${APP_DIR}/.env"
SERVICE_USER="onionhafen"
PANEL_SERVICE="onionhafen-panel"
SERVICE_IDS=(panel vaultwarden privatebin searxng freshrss linkding)
TOR_START_EPOCH=0

# ── Basis: DNS, Zeit ────────────────────────────────────────────────────────
ensure_timezone() {
  if [[ -f "/usr/share/zoneinfo/${TZ_NAME}" ]]; then
    ln -sf "/usr/share/zoneinfo/${TZ_NAME}" /etc/localtime
    echo "${TZ_NAME}" > /etc/timezone
    timedatectl set-timezone "${TZ_NAME}" >/dev/null 2>&1 || true
    ok "Zeitzone: ${TZ_NAME}"
  else
    echo "Europe/Berlin" > /etc/timezone
    ln -sf /usr/share/zoneinfo/Europe/Berlin /etc/localtime 2>/dev/null || true
  fi
}

ensure_dns() {
  local i okc=0
  for i in 1 2 3; do
    if getent hosts deb.debian.org >/dev/null 2>&1; then
      okc=$((okc + 1))
    else
      okc=0
    fi
    sleep 1
  done
  if (( okc >= 3 )); then
    ok "DNS funktioniert."
    return 0
  fi
  info "DNS instabil – setze feste Nameserver (${HOST_DNS:-1.1.1.1}) ..."
  mkdir -p /etc/dhcp/dhclient-enter-hooks.d
  printf '# OnionHafen: resolv.conf nicht von DHCP überschreiben lassen\nmake_resolv_conf() { :; }\n' \
    > /etc/dhcp/dhclient-enter-hooks.d/no-dns
  {
    echo "domain home.arpa"
    echo "search home.arpa"
    [[ -n "${HOST_DNS}" ]] && echo "nameserver ${HOST_DNS}"
    echo "nameserver 1.1.1.1"
    echo "nameserver 9.9.9.9"
  } > /etc/resolv.conf
  getent hosts deb.debian.org >/dev/null 2>&1 || die "DNS im Container weiterhin ohne Funktion (Firewall/Router prüfen)."
  ok "DNS-Fallback aktiv."
}

apt_update_retry() {
  local i
  for i in 1 2 3 4 5; do
    if apt-get update -qq; then return 0; fi
    [[ $i -lt 5 ]] && sleep 2
  done
  die "apt-get update endgültig fehlgeschlagen (5 Versuche) – DNS prüfen: getent hosts deb.debian.org"
}

# ── Pakete & Docker ─────────────────────────────────────────────────────────
install_packages() {
  if dpkg -s ca-certificates curl gnupg openssl tzdata tor python3 python3-venv >/dev/null 2>&1; then
    ok "Basispakete bereits vorhanden (überspringe apt)."
    return 0
  fi
  info "Installiere Basispakete (Tor, Python 3, curl, …) ..."
  apt_update_retry
  # --no-install-recommends + kein python3-pip: vermeidet build-essential/g++ (~300 MB)
  apt-get install -y -qq --no-install-recommends ca-certificates curl gnupg openssl tzdata tar tor \
    python3 python3-venv >/dev/null
  ok "Basispakete installiert ($(tor --version 2>/dev/null | head -1 || echo 'tor'))."
}

install_docker() {
  if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    ok "Docker + Compose bereits vorhanden ($(docker --version 2>/dev/null | awk '{print $3}' | tr -d ',') )."
    systemctl enable --now docker >/dev/null 2>&1 || true
    return 0
  fi
  info "Installiere Docker CE (download.docker.com) ..."
  local codename="" arch
  if [[ -r /etc/os-release ]]; then
    # shellcheck disable=SC1091
    codename="$(. /etc/os-release && printf '%s' "${VERSION_CODENAME:-}")"
  fi
  [[ -n "${codename}" ]] || codename="trixie"
  arch="$(dpkg --print-architecture)"
  mkdir -p /etc/apt/keyrings /etc/apt/sources.list.d
  curl -fsSL --proto '=https' --tlsv1.2 --retry 3 https://download.docker.com/linux/debian/gpg \
    -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.asc] https://download.docker.com/linux/debian %s stable\n' \
    "$arch" "$codename" > /etc/apt/sources.list.d/docker.list
  apt_update_retry
  apt-get install -y -qq docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin >/dev/null
  apt-get clean >/dev/null 2>&1 || true
  systemctl enable --now docker
  docker --version >/dev/null 2>&1 || die "Docker ist nach Installation nicht ausführbar."
  docker compose version >/dev/null 2>&1 || die "docker compose (v2-Plugin) fehlt."
  ok "Docker CE + Compose-Plugin installiert."
}

# ── Quellcode laden ─────────────────────────────────────────────────────────
fetch_source() {
  info "Lade OnionHafen-Quellcode ..."
  local src="/tmp/onionhafen-src"
  rm -rf "$src" && mkdir -p "$src"
  if [[ -f "$LOCAL_TARBALL" ]]; then
    tar --no-same-owner -xzf "$LOCAL_TARBALL" -C "$src" --strip-components=1
    rm -f "$LOCAL_TARBALL"
    ok "Lokales Quell-Archiv verwendet."
  else
    curl -fsSL --retry 3 --connect-timeout 15 "$SOURCE_TARBALL_URL" -o /tmp/onionhafen-source.tgz \
      || die "Quell-Archiv nicht ladbar: $SOURCE_TARBALL_URL"
    tar --no-same-owner -xzf /tmp/onionhafen-source.tgz -C "$src" --strip-components=1
    rm -f /tmp/onionhafen-source.tgz
    ok "Quell-Archiv vom Repo geladen."
  fi

  local f
  for f in app/main.py app/requirements.txt app/static/index.html \
           deploy/docker-compose.yml deploy/searxng-settings.yml deploy/onionhafen-panel.service; do
    [[ -f "${src}/${f}" ]] || die "Unerwartete Repo-Struktur: ${f} fehlt im Quell-Archiv."
  done

  mkdir -p "$APP_DIR"
  rm -rf "$APP_DIR/app" "$APP_DIR/deploy"
  cp -a "${src}/app" "$APP_DIR/app"
  cp -a "${src}/deploy" "$APP_DIR/deploy"
  rm -rf "$APP_DIR/app/__pycache__"
  rm -rf "$src"
}

# ── .env / Secrets (idempotent) ─────────────────────────────────────────────
env_get() { # KEY [FILE]
  local key="$1" file="${2:-$ENV_FILE}" line
  line="$(grep -m1 "^${key}=" "$file" 2>/dev/null || true)"
  printf '%s' "${line#*=}"
}
ensure_var() { # KEY VALUE
  local key="$1" value="$2"
  if ! grep -q "^${key}=" "$ENV_FILE" 2>/dev/null; then
    printf '%s=%s\n' "$key" "$value" >> "$ENV_FILE"
  fi
}
gen_hex() { openssl rand -hex "${1:-16}"; }

prepare_config() {
  info "Konfiguration und Secrets vorbereiten ..."
  mkdir -p "$APP_DIR" "$ETC_DIR" "$TOR_CONF_DIR" "$TOR_DIR"
  touch "$ENV_FILE"
  chmod 600 "$ENV_FILE"

  # Bestehende Installation: Port/Snowflake aus .env übernehmen (Update-sicher)
  if [[ "$MODE" == "update" || -s "$ENV_FILE" ]]; then
    local old_port old_sf
    old_port="$(env_get PANEL_PORT)"
    old_sf="$(env_get SNOWFLAKE_ENABLED)"
    [[ "$old_port" =~ ^[0-9]+$ ]] && PANEL_PORT="$old_port"
    [[ "$old_sf" == "0" || "$old_sf" == "1" ]] && SNOWFLAKE_ENABLED="$old_sf"
  fi

  if ! grep -q '^# OnionHafen' "$ENV_FILE" 2>/dev/null; then
    {
      echo "# OnionHafen – automatisch erzeugte Konfiguration"
      echo "# Bei --update bleiben vorhandene Werte erhalten (Secrets, Ports, Image-Tags)."
    } >> "$ENV_FILE"
  fi

  ensure_var "TZ" "$TZ_NAME"
  ensure_var "PANEL_PORT" "$PANEL_PORT"
  ensure_var "SNOWFLAKE_ENABLED" "$SNOWFLAKE_ENABLED"
  ensure_var "VAULTWARDEN_IMAGE" "vaultwarden/server:latest"
  ensure_var "PRIVATEBIN_IMAGE" "privatebin/nginx-fpm-alpine:stable"
  ensure_var "SEARXNG_IMAGE" "searxng/searxng:latest"
  ensure_var "FRESHRSS_IMAGE" "freshrss/freshrss:1"
  ensure_var "LINKDING_IMAGE" "sissbruecker/linkding:latest"
  ensure_var "SNOWFLAKE_IMAGE" "thetorproject/snowflake-proxy:latest"
  ensure_var "VAULTWARDEN_SIGNUPS_ALLOWED" "true"
  ensure_var "VAULTWARDEN_ADMIN_TOKEN" "$(gen_hex 16)"
  ensure_var "LINK_SUPERUSER_NAME" "admin"
  ensure_var "LINK_SUPERUSER_PASSWORD" "$(gen_hex 12)"
  ensure_var "LINKDING_DISABLE_BACKGROUND_TASKS" "False"
  ensure_var "FRESHRSS_ADMIN_USER" "admin"
  ensure_var "FRESHRSS_ADMIN_PASSWORD" "$(gen_hex 12)"
  ensure_var "FRESHRSS_ADMIN_EMAIL" "admin@onionhafen.local"
  ensure_var "FRESHRSS_CRON_MIN" "15,45"
  ensure_var "SEARXNG_SECRET" "$(gen_hex 24)"
  ensure_var "SEARXNG_BASE_URL" ""
  chmod 600 "$ENV_FILE"

  # Werte aus .env laden (für Compose-Port, Tor, Panel)
  PANEL_PORT="$(env_get PANEL_PORT)"
  SNOWFLAKE_ENABLED="$(env_get SNOWFLAKE_ENABLED)"
  [[ "$PANEL_PORT" =~ ^[0-9]+$ ]] || die "PANEL_PORT in .env ungültig."
  [[ "$SNOWFLAKE_ENABLED" == "0" || "$SNOWFLAKE_ENABLED" == "1" ]] || SNOWFLAKE_ENABLED=1
}

render_config_files() {
  info "Render docker-compose.yml, SearXNG- und Tor-Konfiguration ..."
  cp -f "${APP_DIR}/deploy/docker-compose.yml" "${APP_DIR}/docker-compose.yml"

  mkdir -p \
    "${APP_DIR}/data/vaultwarden" \
    "${APP_DIR}/data/privatebin" \
    "${APP_DIR}/data/freshrss" \
    "${APP_DIR}/data/freshrss-extensions" \
    "${APP_DIR}/data/linkding" \
    "${APP_DIR}/searxng"
  # PrivateBin-Image erwartet UID/GID 65534:82 für /srv/data
  chown -R 65534:82 "${APP_DIR}/data/privatebin"

  # settings.yml wird bei install/update aus dem Template erneuert (Secret aus .env).
  local secret
  secret="$(env_get SEARXNG_SECRET)"
  sed "s|__SEARXNG_SECRET__|${secret}|g" "${APP_DIR}/deploy/searxng-settings.yml" \
    > "${APP_DIR}/searxng/settings.yml"
  chmod 644 "${APP_DIR}/searxng/settings.yml"

  # Tor: Hidden Services + SOCKS nur für Docker-Netz/Loopback
  local torrc="${TOR_CONF_DIR}/90-onionhafen.conf"
  {
    echo "# OnionHafen – automatisch erzeugt (--update überschreibt diese Datei)"
    echo "# SOCKS für SearXNG (Docker-Netz 172.28.0.0/24) und lokale Tools"
    echo "# Port 9051, weil Debian-Default bereits SocksPort 9050 (Loopback) setzt"
    echo "SocksPort 0.0.0.0:9051"
    echo "DataDirectoryGroupReadable 1"
    echo "SocksPolicy accept 172.28.0.0/24"
    echo "SocksPolicy accept 127.0.0.1/32"
    echo "SocksPolicy reject *"
    echo "HiddenServiceDir ${TOR_DIR}/panel"
    echo "HiddenServiceDirGroupReadable 1"
    echo "HiddenServicePort 80 127.0.0.1:${PANEL_PORT}"
    echo "HiddenServiceDir ${TOR_DIR}/vaultwarden"
    echo "HiddenServiceDirGroupReadable 1"
    echo "HiddenServicePort 80 127.0.0.1:8200"
    echo "HiddenServiceDir ${TOR_DIR}/privatebin"
    echo "HiddenServiceDirGroupReadable 1"
    echo "HiddenServicePort 80 127.0.0.1:8201"
    echo "HiddenServiceDir ${TOR_DIR}/searxng"
    echo "HiddenServiceDirGroupReadable 1"
    echo "HiddenServicePort 80 127.0.0.1:8202"
    echo "HiddenServiceDir ${TOR_DIR}/freshrss"
    echo "HiddenServiceDirGroupReadable 1"
    echo "HiddenServicePort 80 127.0.0.1:8203"
    echo "HiddenServiceDir ${TOR_DIR}/linkding"
    echo "HiddenServiceDirGroupReadable 1"
    echo "HiddenServicePort 80 127.0.0.1:8204"
  } > "$torrc"
  chmod 644 "$torrc"

  if ! grep -qF '%include /etc/tor/torrc.d/*.conf' "$TORRC_FILE" 2>/dev/null; then
    printf '\n%%include /etc/tor/torrc.d/*.conf\n' >> "$TORRC_FILE"
  fi

  if getent group debian-tor >/dev/null 2>&1; then
    chown debian-tor:debian-tor "$TOR_DIR"
    chmod 750 "$TOR_DIR"
    # DataDirectory group-lesbar (750) für den Panel-User in Gruppe debian-tor;
    # Secret-Keys bleiben 600, nur hostname (640) und Verzeichnisse sind lesbar.
    if [[ -d "$TOR_DATA_DIR" ]]; then
      chown debian-tor:debian-tor "$TOR_DATA_DIR"
      chmod 750 "$TOR_DATA_DIR"
    fi
  fi
}

# ── Tor starten ─────────────────────────────────────────────────────────────
start_tor() {
  info "Starte Tor mit ${#SERVICE_IDS[@]} Hidden Services ..."
  systemctl enable tor >/dev/null 2>&1 || true
  TOR_START_EPOCH="$(date +%s)"
  systemctl restart tor
  local i id missing
  for i in $(seq 1 60); do
    missing=""
    for id in "${SERVICE_IDS[@]}"; do
      [[ -s "${TOR_DIR}/${id}/hostname" ]] || missing="${missing} ${id}"
    done
    if [[ -z "$missing" ]]; then
      ok "Tor läuft, alle ${#SERVICE_IDS[@]} Onion-Adressen erzeugt."
      return 0
    fi
    local tor_state
    tor_state="$(systemctl is-active tor@default 2>/dev/null || true)"
    case "$tor_state" in
      activating|active|reloading) ;;
      *) err "tor@default-Status: ${tor_state:-unbekannt}"; break ;;
    esac
    sleep 2
  done
  err "Tor hat nicht alle Onion-Adressen erzeugt (fehlend:${missing:- unbekannt})."
  journalctl -u tor -u tor@default -n 40 --no-pager >&2 || true
  die "Tor-Start fehlgeschlagen – siehe journalctl -u tor@default."
}

# ── Tor-Bootstrap (nicht fatal, aber ehrlicher Hinweis) ─────────────────────
check_tor_bootstrap() {
  local i
  for i in $(seq 1 20); do
    if journalctl -u tor@default --since "@${TOR_START_EPOCH}" --no-pager 2>/dev/null | grep -q 'Bootstrapped 100%'; then
      ok "Tor ist zu 100% gebootstrappt."
      return 0
    fi
    sleep 2
  done
  warn "Tor hat noch nicht 100% gebootstrappt (Egress-Firewall/Netz blockiert evtl. Tor-Relays)."
  warn "Onion-Adressen sind erzeugt, aber erst nach erfolgreichem Bootstrap erreichbar; SearXNG braucht den Tor-Circuit."
  return 0
}

# ── Panel-Benutzer, venv, Service ───────────────────────────────────────────
setup_panel() {
  info "Richte Panel-Benutzer und systemd-Service ein ..."
  if ! id -u "$SERVICE_USER" >/dev/null 2>&1; then
    useradd --system --no-create-home --shell /usr/sbin/nologin "$SERVICE_USER"
  fi
  if getent group debian-tor >/dev/null 2>&1; then
    usermod -aG debian-tor "$SERVICE_USER"
  fi

  if [[ ! -x "${APP_DIR}/.venv/bin/python" ]]; then
    python3 -m venv "${APP_DIR}/.venv"
  fi
  "${APP_DIR}/.venv/bin/pip" install --quiet --disable-pip-version-check -r "${APP_DIR}/app/requirements.txt"

  chown -R "${SERVICE_USER}:${SERVICE_USER}" "${APP_DIR}/app"
  chmod -R u=rwX,go=rX "${APP_DIR}/app"

  cat > "${ETC_DIR}/panel.env" <<ENVEOF
ONIONHAFEN_ONION_DIR=${TOR_DIR}
ONIONHAFEN_PANEL_PORT=${PANEL_PORT}
ONIONHAFEN_SNOWFLAKE_ENABLED=${SNOWFLAKE_ENABLED}
ONIONHAFEN_LAN_HOST=
PYTHONUNBUFFERED=1
ENVEOF
  chmod 644 "${ETC_DIR}/panel.env"

  sed -e "s|__APP_DIR__|${APP_DIR}|g" -e "s|__PANEL_PORT__|${PANEL_PORT}|g" \
    "${APP_DIR}/deploy/onionhafen-panel.service" > "${SYSTEMD_DIR}/${PANEL_SERVICE}.service"
  chmod 644 "${SYSTEMD_DIR}/${PANEL_SERVICE}.service"
  systemctl daemon-reload
  systemctl enable "${PANEL_SERVICE}" >/dev/null 2>&1 || true
  systemctl restart "${PANEL_SERVICE}"
}

# ── Docker Compose ──────────────────────────────────────────────────────────
compose() {
  docker compose --project-directory "$APP_DIR" -f "${APP_DIR}/docker-compose.yml" \
    --env-file "${APP_DIR}/.env" "$@"
}

start_stack() {
  info "Starte Docker-Stack (Images ziehen kann etwas dauern) ..."
  if [[ "$SNOWFLAKE_ENABLED" == "1" ]]; then
    compose --profile snowflake pull
    compose --profile snowflake up -d --remove-orphans
  else
    compose --profile snowflake rm -sf snowflake >/dev/null 2>&1 || true
    compose pull
    compose up -d --remove-orphans
  fi
  ok "Docker-Stack gestartet."
}

wait_ready() {
  info "Warte auf Dienste (bis 240 s) ..."
  local deadline=$((SECONDS + 240)) code="" svc port path
  local checks=(
    "panel:${PANEL_PORT}:/health"
    "vaultwarden:8200:/alive"
    "privatebin:8201:/"
    "searxng:8202:/healthz"
    "freshrss:8203:/"
    "linkding:8204:/health"
  )
  while (( SECONDS < deadline )); do
    local all_ok=1
    for item in "${checks[@]}"; do
      IFS=: read -r svc port path <<< "$item"
      code="$(curl -sL -o /dev/null --max-time 3 -w '%{http_code}' "http://127.0.0.1:${port}${path}" || true)"
      if [[ "$code" != "200" ]]; then
        all_ok=0
        break
      fi
    done
    if (( all_ok == 1 )); then
      ok "Alle Web-Dienste antworten (HTTP 200)."
      return 0
    fi
    sleep 2
  done
  err "Nicht alle Dienste wurden rechtzeitig bereit (letzter Check: ${svc:-?} → HTTP ${code:-000})."
  compose ps >&2 || true
  for svc in vaultwarden privatebin searxng freshrss linkding; do
    echo "--- Logs ${svc} ---" >&2
    compose logs --tail 25 "$svc" >&2 || true
  done
  journalctl -u tor -n 30 --no-pager >&2 || true
  journalctl -u "$PANEL_SERVICE" -n 30 --no-pager >&2 || true
  die "Stack nicht rechtzeitig bereit."
}

write_credentials() {
  local host=""
  host="$(hostname -I 2>/dev/null | awk '{print $1}')" || true
  [[ -n "$host" ]] || host="<CT-IP>"
  local panel_onion="" id url
  [[ -s "${TOR_DIR}/panel/hostname" ]] && panel_onion="$(cat "${TOR_DIR}/panel/hostname")"

  cat > "$CRED_FILE" <<EOF
OnionHafen – Zugangsdaten (vertraulich!)
=======================================================
Erstellt: $(date -Is)
Panel (LAN):      http://${host}:${PANEL_PORT}
Panel (Onion):    http://${panel_onion:-<wird erzeugt>}

Vaultwarden:      http://${host}:8200  (ersten Account anlegen)
                  Admin-Token: $(env_get VAULTWARDEN_ADMIN_TOKEN)
PrivateBin:       http://${host}:8201  (kein Login)
SearXNG:          http://${host}:8202  (kein Login, ausgehend über Tor)
FreshRSS:         http://${host}:8203
                  Benutzer: $(env_get FRESHRSS_ADMIN_USER)
                  Passwort: $(env_get FRESHRSS_ADMIN_PASSWORD)
                  E-Mail:   $(env_get FRESHRSS_ADMIN_EMAIL)
Linkding:         http://${host}:8204
                  Benutzer: $(env_get LINK_SUPERUSER_NAME)
                  Passwort: $(env_get LINK_SUPERUSER_PASSWORD)
Snowflake-Proxy:  $([[ "$SNOWFLAKE_ENABLED" == "1" ]] && echo "aktiv" || echo "aus")

Onion-Adressen (im Tor Browser öffnen):
EOF
  for id in "${SERVICE_IDS[@]}"; do
    url=""
    [[ -s "${TOR_DIR}/${id}/hostname" ]] && url="$(cat "${TOR_DIR}/${id}/hostname")"
    printf '  %-12s http://%s\n' "$id" "${url:-<wird erzeugt>}" >> "$CRED_FILE"
  done
  chmod 600 "$CRED_FILE"
  ok "Zugangsdaten geschrieben: ${CRED_FILE} (chmod 600)."
}

main() {
  ensure_timezone
  ensure_dns
  install_packages
  install_docker
  fetch_source
  prepare_config
  render_config_files
  start_tor
  start_stack
  setup_panel
  wait_ready
  check_tor_bootstrap
  write_credentials
  ok "OnionHafen-Innensetup abgeschlossen (Modus: ${MODE})."
}

main "$@"
