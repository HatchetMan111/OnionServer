"""Tests für das OnionHafen-Panel (FastAPI)."""

from __future__ import annotations

import sys
from pathlib import Path

import pytest
from fastapi.testclient import TestClient

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT))

import app.main as panel  # noqa: E402

ONION_A = "a" * 56 + ".onion"
ONION_B = "b" * 56 + ".onion"


def _write_onion(base: Path, service_id: str, host: str) -> None:
    directory = base / service_id
    directory.mkdir(parents=True, exist_ok=True)
    (directory / "hostname").write_text(host + "\n", encoding="utf-8")


@pytest.fixture()
def onion_dir(tmp_path: Path) -> Path:
    base = tmp_path / "onion"
    base.mkdir()
    _write_onion(base, "vaultwarden", ONION_A)
    _write_onion(base, "panel", ONION_B)
    _write_onion(base, "searxng", "not-an-onion")  # ungültig → ignoriert
    return base


def test_health():
    client = TestClient(panel.app)
    response = client.get("/health")
    assert response.status_code == 200
    data = response.json()
    assert data["status"] == "ok"
    assert data["service"] == "onionhafen-panel"


def test_build_status(onion_dir: Path):
    online_ports = {8200, 8202, 8203, 8204}
    calls = []

    def fake_probe(port: int, path: str) -> bool:
        calls.append((port, path))
        return port in online_ports

    data = panel.build_status(
        onion_dir=onion_dir,
        lan_host="10.0.0.5",
        panel_port=8484,
        snowflake_enabled=True,
        probe=fake_probe,
    )

    assert data["app"] == "OnionHafen"
    assert data["lan_host"] == "10.0.0.5"
    assert data["panel"]["lan_url"] == "http://10.0.0.5:8484"
    assert data["panel"]["onion_url"] == f"http://{ONION_B}"
    assert data["tor"] == {"onions_ready": 2, "onions_total": 6}
    assert data["snowflake"] == {"enabled": True}

    services = {svc["id"]: svc for svc in data["services"]}
    assert list(services) == ["vaultwarden", "privatebin", "searxng", "freshrss", "linkding"]
    assert services["vaultwarden"]["onion_url"] == f"http://{ONION_A}"
    assert services["vaultwarden"]["lan_url"] == "http://10.0.0.5:8200"
    assert services["vaultwarden"]["online"] is True
    assert services["privatebin"]["onion_url"] is None
    assert services["privatebin"]["online"] is False
    assert services["searxng"]["onion_url"] is None  # ungültiger hostname
    assert services["searxng"]["online"] is True
    assert services["linkding"]["online"] is True
    assert len(calls) == 5
    assert ("vaultwarden" in services) and services["vaultwarden"]["hint"]
    assert "hint" not in services["privatebin"]


def test_build_status_missing_onion_dir(tmp_path: Path):
    data = panel.build_status(
        onion_dir=tmp_path / "does-not-exist",
        lan_host="10.0.0.5",
        panel_port=8484,
        snowflake_enabled=False,
        probe=lambda port, path: True,
    )
    assert data["tor"] == {"onions_ready": 0, "onions_total": 6}
    assert all(svc["onion_url"] is None for svc in data["services"])
    assert data["snowflake"] == {"enabled": False}


def test_api_status_and_cache(monkeypatch, onion_dir: Path):
    probes = {"count": 0}

    def fake_probe(port: int, path: str) -> bool:
        probes["count"] += 1
        return True

    monkeypatch.setattr(panel, "ONION_DIR", onion_dir)
    monkeypatch.setattr(panel, "LAN_HOST_ENV", "10.0.0.9")
    monkeypatch.setattr(panel, "PANEL_PORT", 8484)
    monkeypatch.setattr(panel, "SNOWFLAKE_ENABLED", True)
    monkeypatch.setattr(panel, "_probe", fake_probe)
    panel._CACHE.update({"ts": 0.0, "key": None, "data": None})

    client = TestClient(panel.app)
    response = client.get("/api/status")
    assert response.status_code == 200
    data = response.json()
    assert data["lan_host"] == "10.0.0.9"
    assert data["tor"]["onions_ready"] == 2
    assert all(svc["online"] for svc in data["services"])
    first_calls = probes["count"]
    assert first_calls == 5

    # Zweiter Aufruf innerhalb der TTL nutzt den Cache (keine neuen Probes).
    data2 = client.get("/api/status").json()
    assert data2["checked_at"] == data["checked_at"]
    assert probes["count"] == first_calls

    # refresh=1 erzwingt neue Probes.
    client.get("/api/status?refresh=1")
    assert probes["count"] == first_calls + 5


def test_api_config(monkeypatch):
    monkeypatch.setattr(panel, "PANEL_PORT", 8484)
    monkeypatch.setattr(panel, "SNOWFLAKE_ENABLED", True)
    client = TestClient(panel.app)
    data = client.get("/api/config").json()
    assert data["app"] == "OnionHafen"
    assert data["service_ids"] == ["vaultwarden", "privatebin", "searxng", "freshrss", "linkding"]


def test_static_index_served():
    client = TestClient(panel.app)
    response = client.get("/")
    assert response.status_code == 200
    assert "text/html" in response.headers["content-type"]
    assert "OnionHafen" in response.text
