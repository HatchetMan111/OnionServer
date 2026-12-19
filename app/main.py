"""OnionHafen – Status-Panel (FastAPI).

Liest die von Tor erzeugten .onion-Hostnamen (Verzeichnis per Env
ONIONHAFEN_ONION_DIR, Standard /var/lib/tor/onion) und prüft die lokalen
Dienste auf 127.0.0.1. Liefert nur Metadaten/Status – keine Secrets.
"""

from __future__ import annotations

import concurrent.futures
import ipaddress
import os
import subprocess
import threading
import time
import urllib.error
import urllib.request
from datetime import datetime, timezone
from pathlib import Path
from typing import Any, Callable

from fastapi import FastAPI, Query
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles

APP_NAME = "OnionHafen"
APP_VERSION = "1.0.0"

STATIC_DIR = Path(__file__).resolve().parent / "static"

# Ports/Health-Pfade sind mit docker-compose.yml und dem Installer abgestimmt.
SERVICES: list[dict[str, Any]] = [
    {
        "id": "vaultwarden",
        "name": "Vaultwarden",
        "tagline": "Passwörter & Tresor",
        "description": "Bitwarden-kompatibler Passwort-Manager. Im Tor Browser über die .onion-Adresse öffnen.",
        "port": 8200,
        "health_path": "/alive",
        "icon": "lock",
        "hint": "Web-Vault braucht einen sicheren Kontext – im Tor Browser über .onion nutzen.",
    },
    {
        "id": "privatebin",
        "name": "PrivateBin",
        "tagline": "Verschlüsselter Pastebin",
        "description": "Texte und Dateien Ende-zu-Ende-verschlüsselt teilen. Der Server sieht nur Geheimtext.",
        "port": 8201,
        "health_path": "/",
        "icon": "paste",
    },
    {
        "id": "searxng",
        "name": "SearXNG",
        "tagline": "Private Meta-Suche",
        "description": "Meta-Suchmaschine ohne Tracking. Alle ausgehenden Suchanfragen laufen über das Tor-Netz.",
        "port": 8202,
        "health_path": "/healthz",
        "icon": "search",
        "hint": "Ausgehende Suchanfragen gehen über Tor – einzelne Engines können dadurch langsamer oder blockiert sein.",
    },
    {
        "id": "freshrss",
        "name": "FreshRSS",
        "tagline": "RSS-Reader",
        "description": "Eigener Feed-Reader mit Web-UI, SQLite und automatischem Cron-Abruf.",
        "port": 8203,
        "health_path": "/",
        "icon": "rss",
    },
    {
        "id": "linkding",
        "name": "Linkding",
        "tagline": "Lesezeichen",
        "description": "Selbstgehostete Lesezeichen-Verwaltung mit Tags, Suche und Import.",
        "port": 8204,
        "health_path": "/health",
        "icon": "bookmark",
    },
]

ONION_DIR = Path(os.environ.get("ONIONHAFEN_ONION_DIR", "/var/lib/tor/onion"))
PANEL_PORT = int(os.environ.get("ONIONHAFEN_PANEL_PORT", "8484"))
LAN_HOST_ENV = os.environ.get("ONIONHAFEN_LAN_HOST", "").strip()
SNOWFLAKE_ENABLED = os.environ.get("ONIONHAFEN_SNOWFLAKE_ENABLED", "1").strip().lower() in {
    "1",
    "true",
    "yes",
    "on",
}

_STATE_LOCK = threading.Lock()
_CACHE: dict[str, Any] = {"ts": 0.0, "key": None, "data": None}
_CACHE_TTL = 4.0

app = FastAPI(title=f"{APP_NAME} Panel", version=APP_VERSION, docs_url=None, redoc_url=None)


def _detect_lan_host() -> str:
    """IPv4 des Containers ermitteln (überschreibbar per Env)."""
    if LAN_HOST_ENV:
        return LAN_HOST_ENV
    try:
        out = subprocess.check_output(["hostname", "-I"], text=True, timeout=2)
    except (OSError, subprocess.SubprocessError):
        out = ""
    for token in out.split():
        try:
            ip = ipaddress.ip_address(token)
        except ValueError:
            continue
        if ip.version == 4 and not ip.is_loopback:
            return token
    return "127.0.0.1"


def _onion_url(service_id: str, onion_dir: Path) -> str | None:
    """.onion-URL aus dem von Tor geschriebenen hostname-File lesen."""
    hostname_file = onion_dir / service_id / "hostname"
    try:
        host = hostname_file.read_text(encoding="utf-8").strip()
    except OSError:
        return None
    if not host or not host.endswith(".onion"):
        return None
    return f"http://{host}"


def _probe(port: int, path: str, timeout: float = 1.6) -> bool:
    """HTTP-Health-Check gegen 127.0.0.1; 2xx/3xx/404 zählen als erreichbar."""
    url = f"http://127.0.0.1:{port}{path}"
    request = urllib.request.Request(url, headers={"User-Agent": f"{APP_NAME}-Panel/{APP_VERSION}"})
    try:
        with urllib.request.urlopen(request, timeout=timeout) as response:  # noqa: S310 (nur Loopback)
            return 200 <= response.status < 500
    except urllib.error.HTTPError as exc:
        return exc.code < 500
    except (OSError, urllib.error.URLError, ValueError):
        return False


def build_status(
    *,
    onion_dir: Path | None = None,
    lan_host: str | None = None,
    panel_port: int | None = None,
    snowflake_enabled: bool | None = None,
    probe: Callable[[int, str], bool] | None = None,
) -> dict[str, Any]:
    """Statusdaten bauen (Parameter für Tests injizierbar)."""
    onion_dir = onion_dir if onion_dir is not None else ONION_DIR
    lan_host = lan_host if lan_host is not None else _detect_lan_host()
    panel_port = panel_port if panel_port is not None else PANEL_PORT
    snowflake_enabled = SNOWFLAKE_ENABLED if snowflake_enabled is None else snowflake_enabled
    probe = probe or _probe

    with concurrent.futures.ThreadPoolExecutor(max_workers=len(SERVICES)) as pool:
        online = list(pool.map(lambda svc: probe(svc["port"], svc["health_path"]), SERVICES))

    services: list[dict[str, Any]] = []
    for svc, is_online in zip(SERVICES, online):
        onion_url = _onion_url(svc["id"], onion_dir)
        entry: dict[str, Any] = {
            "id": svc["id"],
            "name": svc["name"],
            "tagline": svc["tagline"],
            "description": svc["description"],
            "icon": svc["icon"],
            "port": svc["port"],
            "lan_url": f"http://{lan_host}:{svc['port']}",
            "onion_url": onion_url,
            "online": bool(is_online),
        }
        if svc.get("hint"):
            entry["hint"] = svc["hint"]
        services.append(entry)

    panel_onion = _onion_url("panel", onion_dir)
    onion_total = len(SERVICES) + 1  # Dienste + Panel selbst
    onion_ready = sum(1 for svc in services if svc["onion_url"]) + (1 if panel_onion else 0)

    return {
        "app": APP_NAME,
        "version": APP_VERSION,
        "lan_host": lan_host,
        "panel": {
            "port": panel_port,
            "lan_url": f"http://{lan_host}:{panel_port}",
            "onion_url": panel_onion,
        },
        "tor": {
            "onions_ready": onion_ready,
            "onions_total": onion_total,
        },
        "snowflake": {"enabled": bool(snowflake_enabled)},
        "services": services,
        "checked_at": datetime.now(timezone.utc).isoformat(timespec="seconds"),
    }


def _cached_status(force: bool = False) -> dict[str, Any]:
    key = (str(ONION_DIR), LAN_HOST_ENV, PANEL_PORT, SNOWFLAKE_ENABLED)
    now = time.monotonic()
    with _STATE_LOCK:
        fresh = _CACHE["data"] is not None and _CACHE["key"] == key and (now - _CACHE["ts"]) < _CACHE_TTL
        if fresh and not force:
            return _CACHE["data"]  # type: ignore[return-value]
    data = build_status()
    with _STATE_LOCK:
        _CACHE.update({"ts": time.monotonic(), "key": key, "data": data})
    return data


@app.get("/health")
def health() -> dict[str, str]:
    return {"status": "ok", "service": "onionhafen-panel", "version": APP_VERSION}


@app.get("/api/status")
def api_status(refresh: bool = Query(default=False)) -> JSONResponse:
    return JSONResponse(_cached_status(force=refresh))


@app.get("/api/config")
def api_config() -> dict[str, Any]:
    """Kleine, nicht-sensible Konfigurationsauskunft (ohne Secrets)."""
    return {
        "app": APP_NAME,
        "version": APP_VERSION,
        "panel_port": PANEL_PORT,
        "snowflake_enabled": SNOWFLAKE_ENABLED,
        "service_ids": [svc["id"] for svc in SERVICES],
    }


if STATIC_DIR.is_dir():
    app.mount("/", StaticFiles(directory=str(STATIC_DIR), html=True), name="static")
else:
    @app.get("/")
    def index_missing() -> JSONResponse:  # pragma: no cover - nur ohne Frontend-Build
        return JSONResponse(
            {"app": APP_NAME, "hint": "Frontend nicht gebaut (web/: npm ci && npm run build)."},
            status_code=503,
        )
