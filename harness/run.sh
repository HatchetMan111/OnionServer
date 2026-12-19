#!/usr/bin/env bash
# =============================================================================
#  🧪 OnionServer (OnionHafen) – Mock-Harness
#  Testet install/onionhafen.sh End-to-End gegen gemockte Proxmox-Umgebung:
#   - `unshare -rm` mappt den Harness-User auf root (EUID-Prüfung)
#   - pct/pvesh/pveam/pvesm/qm/curl als Mocks in einer Fakebin
#   - Inner-Script wird NICHT ausgeführt; pct exec emuliert dessen Erfolg und
#     zeichnet Env/Argumente auf (das echte Innensetup wird im Live-Test geprüft)
#  Usage: bash harness/run.sh [-v]   (Exit 0 = alle Cases grün)
# =============================================================================
set -u
HERE=$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)
ROOT=$(dirname "$HERE")
SCRIPT="$ROOT/install/onionhafen.sh"
[[ -f "$SCRIPT" ]] || { echo "✘ Installer nicht gefunden: $SCRIPT"; exit 1; }
command -v unshare >/dev/null 2>&1 || { echo "✘ unshare fehlt (util-linux)"; exit 1; }
unshare -rm true 2>/dev/null || { echo "✘ unshare -rm funktioniert hier nicht"; exit 1; }
command -v python3 >/dev/null 2>&1 || { echo "✘ python3 fehlt (für PTY-Interaktionstests)"; exit 1; }

MK=$(mktemp -d /tmp/onionhafen-harness.XXXXXX)
KEEP="${HARNESS_KEEP:-0}"
trap 'if [[ "$KEEP" == "1" ]]; then echo "(Behalten: $MK)"; else rm -rf "$MK"; fi' EXIT

HS="$MK/state"
HOSTBIN="$MK/bin-host"
CASES="$MK/cases"
mkdir -p "$HS" "$HOSTBIN" "$CASES" "$HS/templates" "$HS/pushed"

PASSED=0; FAILED=0; CUR_NAME=""; CUR_DIR=""
pass() { PASSED=$((PASSED + 1)); echo "  ✔ $CUR_NAME – $1"; }
fail() { FAILED=$((FAILED + 1)); echo "  ✘ $CUR_NAME – $1"; [[ -n "${2:-}" ]] && echo "      ↳ $2"; }

assert_exit() {
    if [[ "$2" == "$1" ]]; then pass "exit=$2"; else fail "exit=$2 (erwartet $1)"; dump_case; fi
}
assert_out() {
    if grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then pass "Ausgabe enthält: $1"; else fail "Ausgabe enthält NICHT: $1"; dump_case; fi
}
assert_no_out() {
    if grep -qF -- "$1" "$CUR_DIR/out.log" 2>/dev/null; then fail "Ausgabe enthält (unerwartet): $1"; dump_case; else pass "Ausgabe enthält nicht: $1"; fi
}
assert_file() { if [[ -e "$1" ]]; then pass "Datei/State: $(basename "$1")"; else fail "fehlt: $1"; fi; }
assert_no_file() { if [[ ! -e "$1" ]]; then pass "nicht vorhanden: $(basename "$1")"; else fail "existiert unerwartet: $1"; fi; }
assert_fcontains() {
    if [[ -f "$1" ]] && grep -qF -- "$2" "$1"; then pass "$(basename "$1") enthält: $2"; else fail "$(basename "$1") enthält NICHT: $2"; dump_case; fi
}
assert_calls() {
    local want="$1" needle="$2" got
    got=$(grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -ge "$want" ]]; then pass "Calls ≥$want: $needle (ist $got)"; else fail "Calls <$want: $needle (ist $got)"; dump_case; fi
}
assert_no_calls() {
    local needle="$1" got
    got=$(grep -cF -- "$needle" "$HS/calls.log" 2>/dev/null || true)
    if [[ "$got" -eq 0 ]]; then pass "Calls 0: $needle"; else fail "Calls >0: $needle (ist $got)"; dump_case; fi
}
dump_case() {
    echo "---- out.log ($CUR_NAME) ----"; tail -n 50 "$CUR_DIR/out.log" 2>/dev/null
    echo "---- calls.log ----"; tail -n 30 "$HS/calls.log" 2>/dev/null
}

# ── Echte Binaries in die Fakebin verlinken ─────────────────────────────────
realbin() { env -i /bin/sh -c "command -v $1" || { echo "✘ real binary fehlt: $1"; exit 1; }; }
link_real() {
    local dest="$1"; shift
    local b
    for b in "$@"; do ln -sf "$(realbin "$b")" "$dest/$b"; done
}
link_real "$HOSTBIN" bash sh env awk sed grep cut head tail tr od mktemp tee openssl \
    seq cat mv cp rm mkdir chmod dirname basename sort uniq readlink date printf ls touch \
    stat id uname hostname wc sleep tar gzip du sha256sum ln base64 true false

# ── Mock-Binaries ───────────────────────────────────────────────────────────
cat > "$MK/mock-pvesh" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
echo "pvesh $*" >> "$HS/calls.log"
if [[ "${1:-}" == "get" && "${2:-}" == "/cluster/nextid" ]]; then
  cat "$HS/nextid" 2>/dev/null || echo '"214"'
  exit 0
fi
exit 0
EOF

cat > "$MK/mock-qm" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
echo "qm $*" >> "$HS/calls.log"
case "${1:-}" in
  list) printf '      VMID NAME      STATUS\n'; exit 0 ;;
  status) exit 2 ;;
  *) exit 0 ;;
esac
EOF

cat > "$MK/mock-pvesm" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
echo "pvesm $*" >> "$HS/calls.log"
mode=$(cat "$HS/storage_mode" 2>/dev/null || echo default)
echo "Name             Type     Status     Total (KiB)      Used (KiB) Available (KiB)        %"
case "$mode" in
  thin_small)
    echo "local-lvm       lvmthin  active       10000000       50000000        8388608   5.00%"
    echo "local           dir      active      200000000      100000000      104857600  50.00%" ;;
  none_enough)
    echo "local-lvm       lvmthin  active       10000000       50000000        5242880   5.00%"
    echo "local           dir      active      200000000       90000000       10485760  45.00%" ;;
  only_local)
    echo "local           dir      active      200000000      100000000      104857600  50.00%" ;;
  *)
    echo "local-lvm       lvmthin  active      100000000       50000000       52428800  50.00%"
    echo "local           dir      active      200000000      100000000      104857600  50.00%" ;;
esac
exit 0
EOF

cat > "$MK/mock-pveam" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
echo "pveam $*" >> "$HS/calls.log"
case "${1:-}" in
  list)
    echo "NAME                                                         SIZE"
    cat "$HS/template_list" 2>/dev/null || echo "local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst    123.93MB" ;;
  available)
    echo "debian-13-standard_13.6-1_amd64.tar.zst  Debian 13" ;;
  update|download) : ;;
esac
exit 0
EOF

cat > "$MK/mock-pct" <<'EOF'
#!/usr/bin/env bash
set -u
HS="${HARNESS_STATE:?}"
echo "pct $*" >> "$HS/calls.log"
cmd="${1:-}"; id="${2:-}"
[[ $# -gt 0 ]] && shift
[[ $# -gt 0 ]] && shift

case "$cmd" in
  list)
    printf 'VMID       Status     Lock Name\n'
    [[ -s "$HS/ct_list" ]] && cat "$HS/ct_list"
    exit 0 ;;
  status)
    f="$HS/ct_${id}.status"
    [[ -f "$f" ]] || exit 2
    echo "status: $(cat "$f")"; exit 0 ;;
  config)
    echo "net0: name=eth0,bridge=vmbr0,ip=dhcp,type=veth"
    echo "hostname: $(cat "$HS/ct_${id}.hostname" 2>/dev/null || echo ct-$id)"
    exit 0 ;;
  create)
    if [[ -f "$HS/create_fail" ]]; then echo "mock: create fehlgeschlagen" >&2; exit 255; fi
    tmpl="$1"; shift
    tmpl_base="${tmpl##*/}"
    [[ -f "$HS/templates/$tmpl_base" ]] || { echo "mock: Template $tmpl_base fehlt" >&2; exit 2; }
    printf 'TEMPLATE=%s\nARGS=%s\n' "$tmpl" "$*" > "$HS/ct_${id}.create"
    hostname="ct-$id"; prev=""
    for a in "$@"; do [[ "$prev" == "--hostname" ]] && hostname="$a"; prev="$a"; done
    echo "$id running $hostname" >> "$HS/ct_list"
    echo running > "$HS/ct_${id}.status"
    echo "$hostname" > "$HS/ct_${id}.hostname"
    exit 0 ;;
  start)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    echo running > "$HS/ct_${id}.status"
    sed -i "s|^$id .*|$id running $(cat "$HS/ct_${id}.hostname")|" "$HS/ct_list"
    exit 0 ;;
  stop)
    [[ -f "$HS/ct_${id}.status" ]] || { echo "mock: CT $id unbekannt" >&2; exit 2; }
    echo stopped > "$HS/ct_${id}.status"
    sed -i "s|^$id .*|$id stopped $(cat "$HS/ct_${id}.hostname")|" "$HS/ct_list"
    exit 0 ;;
  destroy)
    sed -i "/^$id /d" "$HS/ct_list"
    rm -f "$HS/ct_${id}".status "$HS/ct_${id}".create "$HS/ct_${id}".hostname
    exit 0 ;;
  push)
    # pct push ID SRC DEST --perms ...
    src="$1"; dst="$2"
    mkdir -p "$HS/pushed/$id$(dirname "$dst")"
    cp "$src" "$HS/pushed/$id$dst"
    exit 0 ;;
  exec)
    [[ "${1:-}" == "--" ]] && shift
    envs=()
    if [[ "${1:-}" == "env" ]]; then
      shift
      while [[ "${1:-}" == *=* && "${1:-}" != -* ]]; do envs+=("$1"); shift; done
    fi
    if [[ ! -f "$HS/ct_${id}.status" || "$(cat "$HS/ct_${id}.status")" != "running" ]]; then
      echo "mock: CT $id läuft nicht" >&2; exit 255
    fi
    joined=" $* "
    if [[ "$joined" == *"onionhafen-inner.sh"* ]]; then
      if [[ -f "$HS/exec_fail" ]]; then echo "mock: exec erzwungener Fehler" >&2; exit 255; fi
      printf '%s\n' "${envs[@]}" "$*" >> "$HS/inner_calls.log"
      echo "✔ Mock: Innensetup erfolgreich."
      exit 0
    fi
    if [[ "$joined" == *"hostname -I"* ]]; then
      cat "$HS/ct_ip" 2>/dev/null || echo "10.120.9.50"; exit 0
    fi
    if [[ "$joined" == *"getent hosts deb.debian.org"* ]]; then exit 0; fi
    if [[ "$joined" == *"rm -f /root/onionhafen-source.tgz"* ]]; then exit 0; fi
    if [[ "$joined" == *"systemctl is-active --quiet onionhafen-panel"* || "$joined" == *"systemctl is-active --quiet tor"* ]]; then exit 0; fi
    if [[ "$joined" == *"systemctl is-active tor"* ]]; then echo active; exit 0; fi
    if [[ "$joined" == *"systemctl is-active onionhafen-panel"* ]]; then echo active; exit 0; fi
    if [[ "$joined" == *"/var/lib/tor/onion/"* && "$joined" == *"hostname"* ]]; then
      svc="${joined#*/var/lib/tor/onion/}"; svc="${svc%%/hostname*}"
      printf '%-56s.onion\n' "$svc" | tr ' ' 'x'
      exit 0
    fi
    if [[ "$joined" == *"runuser -u onionhafen"* ]]; then exit 0; fi
    if [[ "$joined" == *"docker ps"* && "$joined" == *"com.docker.compose.service="* ]]; then
      svc="${joined##*com.docker.compose.service=}"; svc="${svc%% *}"
      if [[ -f "$HS/down_${svc}" ]]; then exit 1; fi
      echo "onionhafen-${svc}"; exit 0
    fi
    if [[ "$joined" == *"docker ps"* ]]; then
      for svc in vaultwarden privatebin searxng freshrss linkding; do echo "onionhafen-${svc}: Up 1 minute"; done
      exit 0
    fi
    if [[ "$joined" == *"cat /root/onionhafen-credentials.txt"* ]]; then
      echo "OnionHafen – Zugangsdaten (Mock)"
      echo "FreshRSS: admin / mockpass"
      exit 0
    fi
    if [[ "$joined" == *"grep -m1 '^PANEL_PORT='"* ]]; then
      cat "$HS/existing_port" 2>/dev/null || true; exit 0
    fi
    if [[ "$joined" == *"grep -m1 '^ONIONHAFEN_SNOWFLAKE_ENABLED='"* ]]; then
      cat "$HS/existing_snowflake" 2>/dev/null || true; exit 0
    fi
    if [[ "$joined" == *"docker compose"* ]]; then exit 0; fi
    exit 0 ;;
  *) exit 0 ;;
esac
EOF

cat > "$MK/mock-curl" <<'EOF'
#!/usr/bin/env bash
HS="${HARNESS_STATE:?}"
echo "curl $*" >> "$HS/calls.log"
url=""; out=""; want_write=0
args=("$@")
i=0
while [[ $i -lt ${#args[@]} ]]; do
  a="${args[$i]}"
  case "$a" in
    -o) out="${args[$((i+1))]:-}"; i=$((i+2)); continue ;;
    -w) want_write=1; i=$((i+2)); continue ;;
    http://*|https://*) url="$a" ;;
  esac
  i=$((i+1))
done
if [[ "$url" == *onionhafen-inner.sh* && -n "$out" ]]; then
  cp "${REAL_ROOT:?}/install/onionhafen-inner.sh" "$out"; exit 0
fi
if (( want_write )); then
  printf '200'
  exit 0
fi
exit 0
EOF

chmod +x "$MK"/mock-* "$HOSTBIN"/* 2>/dev/null || true
ln -sf "$MK/mock-pvesh" "$HOSTBIN/pvesh"
ln -sf "$MK/mock-qm"    "$HOSTBIN/qm"
ln -sf "$MK/mock-pvesm" "$HOSTBIN/pvesm"
ln -sf "$MK/mock-pveam" "$HOSTBIN/pveam"
ln -sf "$MK/mock-pct"   "$HOSTBIN/pct"
ln -sf "$MK/mock-curl"  "$HOSTBIN/curl"

# ── Zustand zurücksetzen ────────────────────────────────────────────────────
reset_state() {
    rm -rf "$HS"; mkdir -p "$HS/templates" "$HS/pushed"
    : > "$HS/calls.log"
    : > "$HS/ct_list"
    echo '"214"' > "$HS/nextid"
    echo "10.120.9.50" > "$HS/ct_ip"
    echo "default" > "$HS/storage_mode"
    touch "$HS/templates/debian-13-standard_13.6-1_amd64.tar.zst"
}

# ── Script-Aufruf im User-Namespace (EUID 0) ────────────────────────────────
run_script() {
    local out="$CUR_DIR/out.log"
    unshare -rm env -i \
        PATH="$HOSTBIN" \
        HARNESS_STATE="$HS" REAL_ROOT="$ROOT" \
        HOME=/root TERM=dumb LANG=C.UTF-8 \
        bash "$SCRIPT" "$@" > "$out" 2>&1
    return $?
}
run_script_via_bash_c() { # One-Liner-Simulation: bash -c "$(cat script)" --status
    local out="$CUR_DIR/out.log"
    unshare -rm env -i \
        PATH="$HOSTBIN" \
        HARNESS_STATE="$HS" REAL_ROOT="$ROOT" \
        HOME=/root TERM=dumb LANG=C.UTF-8 \
        bash -c "$(cat "$SCRIPT")" "$@" > "$out" 2>&1
    return $?
}
run_script_pty() { # interaktiver Aufruf mit echtem PTY; Antworten kommen über stdin
    local out="$CUR_DIR/out.log" ans="$CUR_DIR/answers.txt" cmd a
    cat > "$ans"
    cmd="unshare -rm env -i PATH=$(printf '%q' "$HOSTBIN") HARNESS_STATE=$(printf '%q' "$HS") REAL_ROOT=$(printf '%q' "$ROOT") HOME=/root TERM=dumb LANG=C.UTF-8 bash $(printf '%q' "$SCRIPT")"
    for a in "$@"; do cmd+=" $(printf '%q' "$a")"; done
    # shellcheck disable=SC2086  # cmd ist absichtlich ein Wortstring für sh -c im PTY-Treiber
    python3 "$HERE/pty_drive.py" "$ans" -- /bin/sh -c "$cmd" > "$out" 2>&1
    return $?
}

# Hilfsfunktion: bestehenden Container anlegen
seed_ct() { # ID STATUS HOSTNAME
    echo "$1 $2 $3" >> "$HS/ct_list"
    echo "$2" > "$HS/ct_$1.status"
    echo "$3" > "$HS/ct_$1.hostname"
}

# ═════════════════════════════════════════════════════════════════════════════
t() { CUR_NAME="$1"; CUR_DIR="$CASES/case-$PASSED-$FAILED-$RANDOM"; mkdir -p "$CUR_DIR"; reset_state; }

# 1) --help
t "help"
run_script --help; rc=$?
assert_exit 0 "$rc"
assert_out "OnionHafen – Proxmox-VE-Installer"
assert_out "--no-snowflake"

# 2) Wertlose Option
t "missing value"
run_script --id; rc=$?
assert_exit 1 "$rc"
assert_out "braucht einen Wert"

# 3) Ungültige Werte
t "invalid port"
run_script --non-interactive --port 80; rc=$?
assert_exit 1 "$rc"; assert_out "Panel-Port"

t "invalid disk"
run_script --non-interactive --rootfs 4; rc=$?
assert_exit 1 "$rc"; assert_out "Disk-Größe"

t "static ip without gateway"
run_script --non-interactive --ip 10.0.0.50/24; rc=$?
assert_exit 1 "$rc"; assert_out "gateway"

# 4) Frische Installation (Defaults): ID vom nextid, Thin-Pool, Snowflake an
t "fresh install default"
run_script --non-interactive --password testpw123; rc=$?
assert_exit 0 "$rc"
[[ -f "$HS/ct_214.create" ]] && pass "Container 214 angelegt" || fail "ct_214.create fehlt"
assert_fcontains "$HS/ct_214.create" "TEMPLATE=local:vztmpl/debian-13-standard_13.6-1_amd64.tar.zst"
assert_fcontains "$HS/ct_214.create" "--hostname onionhafen"
assert_fcontains "$HS/ct_214.create" "--cores 4"
assert_fcontains "$HS/ct_214.create" "--memory 4096"
assert_fcontains "$HS/ct_214.create" "--rootfs local-lvm:16"
assert_fcontains "$HS/ct_214.create" "--unprivileged 1"
assert_fcontains "$HS/ct_214.create" "--features nesting=1,keyctl=1"
assert_fcontains "$HS/ct_214.create" "--onboot 1"
assert_fcontains "$HS/ct_214.create" "ip=dhcp"
assert_out "Storage: local-lvm"
assert_out "http://10.120.9.50:8484"
assert_out "http://panelxxxx"
assert_out "http://linkdingxxxx"
assert_out "Snowflake    : aktiv"
assert_out "FreshRSS: admin / mockpass"
assert_out "Root-Passwort: testpw123"
assert_file "$HS/pushed/214/root/onionhafen-inner.sh"
assert_file "$HS/pushed/214/root/onionhafen-install.conf"
assert_file "$HS/pushed/214/root/onionhafen-source.tgz"
assert_fcontains "$HS/pushed/214/root/onionhafen-install.conf" "MODE=install"
assert_fcontains "$HS/pushed/214/root/onionhafen-install.conf" "SNOWFLAKE_ENABLED=1"
assert_fcontains "$HS/pushed/214/root/onionhafen-install.conf" "PANEL_PORT=8484"
assert_calls 1 "env MODE=install"
assert_no_out "FEHLER"

# 5) --no-snowflake + statische IP + Custom-Port
t "fresh install static ip no snowflake"
run_script --non-interactive --id 217 --ip 10.0.0.77/24 --gateway 10.0.0.1 --no-snowflake --port 8500 --password p2; rc=$?
assert_exit 0 "$rc"
assert_fcontains "$HS/ct_217.create" "ip=10.0.0.77/24,gw=10.0.0.1"
assert_fcontains "$HS/pushed/217/root/onionhafen-install.conf" "SNOWFLAKE_ENABLED=0"
assert_fcontains "$HS/pushed/217/root/onionhafen-install.conf" "PANEL_PORT=8500"
assert_out "Panel (LAN)  : http://10.120.9.50:8500"
assert_out "Snowflake    : aus"
assert_no_calls "service=snowflake"

# 6) Storage: Thin-Pool zu klein → dir-Storage + Warnung
t "storage fallback to dir"
echo "thin_small" > "$HS/storage_mode"
run_script --non-interactive --id 218 --password p3; rc=$?
assert_exit 0 "$rc"
assert_fcontains "$HS/ct_218.create" "--rootfs local:16"
assert_out "Thin-Pool 'local-lvm' hat nur"
assert_out "nutze 'local'"

# 7) Kein Storage groß genug → größter mit Warnung
t "storage none enough"
echo "none_enough" > "$HS/storage_mode"
run_script --non-interactive --id 219 --password p4; rc=$?
assert_exit 0 "$rc"
assert_fcontains "$HS/ct_219.create" "--rootfs local:16"
assert_out "Kein Storage hat 16 GB frei"

# 8) ID belegt → Fehler, kein create
t "id occupied"
seed_ct 214 running fremdct
run_script --non-interactive --id 214 --password p5; rc=$?
assert_exit 1 "$rc"
assert_no_file "$HS/ct_214.create.bak"
assert_out "ID 214 ist bereits belegt"

# 9) Bestehender OnionHafen-Container: normaler Install-Lauf → Update-Hinweis (non-interaktiv)
t "existing install noninteractive"
seed_ct 220 running onionhafen
run_script --non-interactive --password p6; rc=$?
assert_exit 1 "$rc"
assert_out "existiert bereits"
assert_out "--update"
assert_no_calls "pct create"

# 10) --update: bestehender Container, Custom-Port aus panel.env
t "update existing custom port"
seed_ct 220 running onionhafen
echo "9000" > "$HS/existing_port"
echo "1" > "$HS/existing_snowflake"
run_script --update; rc=$?
assert_exit 0 "$rc"
assert_no_calls "pct create"
assert_fcontains "$HS/pushed/220/root/onionhafen-install.conf" "MODE=update"
assert_fcontains "$HS/pushed/220/root/onionhafen-install.conf" "PANEL_PORT=9000"
assert_out "http://10.120.9.50:9000"
assert_calls 1 "env MODE=update"

# 11) --force löscht bestehenden OnionHafen-Container und legt neu an
t "force recreate"
seed_ct 221 running onionhafen
run_script --non-interactive --force --id 221 --password p7; rc=$?
assert_exit 0 "$rc"
assert_calls 1 "pct stop 221"
assert_calls 1 "pct destroy 221 --purge"
assert_file "$HS/ct_221.create"
assert_out "ALLE Daten"

# 12) --uninstall ohne --yes (nicht interaktiv) → nichts gelöscht
t "uninstall abort"
seed_ct 222 running onionhafen
run_script --uninstall < /dev/null; rc=$?
assert_exit 0 "$rc"
assert_out "Abgebrochen"
assert_no_calls "pct destroy"

# 13) --uninstall --yes
t "uninstall yes"
seed_ct 222 running onionhafen
run_script --uninstall --yes; rc=$?
assert_exit 0 "$rc"
assert_calls 1 "pct destroy 222 --purge"
assert_out "gelöscht"

# 14) --status
t "status"
seed_ct 223 running onionhafen
run_script --status; rc=$?
assert_exit 0 "$rc"
assert_out "CT 223 (onionhafen) – running"
assert_out "Panel     : http://10.120.9.50:8484"
assert_out "http://searxng"
assert_out "Health    : HTTP 200"
assert_out "onionhafen-vaultwarden: Up 1 minute"

# 15) Status: Container gestoppt
t "status stopped"
seed_ct 224 stopped onionhafen
run_script --status; rc=$?
assert_exit 0 "$rc"
assert_out "gestoppt"
assert_out "pct start 224"

# 16) --update ohne Container
t "update missing"
run_script --update; rc=$?
assert_exit 1 "$rc"
assert_out "Kein Container mit Hostname 'onionhafen'"

# 17) Fehler im pct create → Fehlerkette, kein inner
t "create failure"
touch "$HS/create_fail"
run_script --non-interactive --id 225 --password p8; rc=$?
assert_exit 255 "$rc"
assert_out "FEHLER"
assert_out "Exit-Code : 255"
assert_no_calls "env MODE=install"

# 18) Inner-Setup-Fehler → Fehlerkette + Container bleibt
t "inner exec failure"
touch "$HS/exec_fail"
run_script --non-interactive --id 226 --password p9; rc=$?
assert_exit 1 "$rc"
assert_out "In-Container-Setup fehlgeschlagen"
assert_out "Container 226 wurde NICHT gelöscht"

# 19) Onion-Adresse fehlt → Verifikation schlägt fehl
t "missing onion verify"
# pct exec mock liefert leere Onion, wenn down_panel? nein: eigene Steuerung
touch "$HS/down_searxng"
run_script --non-interactive --id 227 --password p10; rc=$?
assert_exit 1 "$rc"
assert_out "Dienste-Container 'searxng' läuft nicht"

# 20) One-Liner-Simulation: bash -c "$(cat script)" --status (Grube $0)
t "bash -c one-liner option"
seed_ct 228 running onionhafen
run_script_via_bash_c --status; rc=$?
assert_exit 0 "$rc"
assert_out "CT 228 (onionhafen) – running"
assert_out "Panel     : http://10.120.9.50:8484"

# 21) One-Liner-Simulation: Remote-Inner-Download via curl-Mock
t "bash -c one-liner fresh install"
run_script_via_bash_c --non-interactive --id 229 --password p11; rc=$?
assert_exit 0 "$rc"
assert_file "$HS/pushed/229/root/onionhafen-inner.sh"
assert_calls 1 "onionhafen-inner.sh"
assert_out "Panel (LAN)  : http://10.120.9.50:8484"

# 22) Auto-ID wenn nextid belegt → scannt weiter
t "nextid occupied fallback"
echo '"230"' > "$HS/nextid"
for id in $(seq 200 230); do seed_ct "$id" running "fremd-$id"; done
run_script --non-interactive --password p12; rc=$?
assert_exit 0 "$rc"
assert_file "$HS/ct_231.create"
assert_out "Container-IP: 10.120.9.50"

# 23) Interaktiv (PTY): Abfragen erscheinen und Werte werden übernommen
t "interactive fresh install custom"
printf '230\n2\n3072\n12\n10.0.0.60/24\n10.0.0.1\nn\ntestpw\n' | run_script_pty; rc=$?
assert_exit 0 "$rc"
assert_out "Container-ID [214]:"
assert_out "CPU-Kerne [4]:"
assert_out "RAM in MB [4096]:"
assert_out "Disk in GB [16]:"
assert_out "Statische IP (CIDR, leer = DHCP):"
assert_out "Gateway:"
assert_out "Snowflake-Proxy aktivieren"
assert_out "[J/n]:"
assert_out "Root-Passwort des Containers (leer = generieren):"
assert_fcontains "$HS/ct_230.create" "--cores 2"
assert_fcontains "$HS/ct_230.create" "--memory 3072"
assert_fcontains "$HS/ct_230.create" "--rootfs local-lvm:12"
assert_fcontains "$HS/ct_230.create" "ip=10.0.0.60/24,gw=10.0.0.1"
assert_fcontains "$HS/pushed/230/root/onionhafen-install.conf" "SNOWFLAKE_ENABLED=0"
assert_out "2 vCPU, 3072 MB RAM, 12 GB Disk"
assert_out "Snowflake    : aus"
assert_out "Root-Passwort: testpw"

# 24) Interaktiv (PTY): bestehender Container → Update-Abfrage, 'n' bricht ab
t "interactive existing prompt"
seed_ct 234 running onionhafen
printf 'n\n' | run_script_pty; rc=$?
assert_exit 1 "$rc"
assert_out "existiert bereits – Update durchführen? [J/n]:"
assert_out "Update:"
assert_no_calls "pct create"

# 25) Interaktiv (PTY): --uninstall fragt nach; 'n' bricht ab
t "interactive uninstall abort"
seed_ct 235 running onionhafen
printf 'n\n' | run_script_pty --uninstall; rc=$?
assert_exit 0 "$rc"
assert_out "wirklich stoppen und löschen?"
assert_out "[j/N]:"
assert_out "Abgebrochen"
assert_file "$HS/ct_235.status"
assert_no_calls "pct destroy"

# 26) Interaktiv (PTY): --uninstall mit 'j' löscht
t "interactive uninstall confirm"
seed_ct 236 running onionhafen
printf 'j\n' | run_script_pty --uninstall; rc=$?
assert_exit 0 "$rc"
assert_out "wirklich stoppen und löschen?"
assert_out "[j/N]:"
assert_out "gelöscht"
assert_no_file "$HS/ct_236.status"

echo
echo "=============================="
echo "  $PASSED/$((PASSED + FAILED)) Assertions grün, $FAILED rot"
echo "=============================="
(( FAILED == 0 ))
