#!/usr/bin/env python3
"""Mobile-Check für das OnionHafen-Panel (Playwright/Chromium, 320–430 px).

Startet provisorische Health-Server auf 8200–8204, ein Uvicorn mit Fake-Onion-
Verzeichnis und prüft alle Pflichtkriterien: kein horizontaler Overflow,
Scroll-Sperre, lesbare Schrift, keine überlaufenden Elemente, Screenshots.
Usage: python3 tests/mobile_check.py [--port 8499]
"""

from __future__ import annotations

import argparse
import http.server
import os
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import urllib.request
from pathlib import Path

from playwright.sync_api import sync_playwright

ROOT = Path(__file__).resolve().parents[1]
WIDTHS = [320, 360, 375, 390, 414, 430]
SERVICE_PORTS = [8200, 8201, 8202, 8203, 8204]
SHOTS = Path("/tmp/onionhafen-mobile")


class DummyHandler(http.server.BaseHTTPRequestHandler):
    def do_GET(self):  # noqa: N802
        body = b'{"status":"ok"}'
        self.send_response(200)
        self.send_header("Content-Type", "application/json")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def log_message(self, *args):  # noqa: D401
        return


def start_dummy_servers() -> list[http.server.ThreadingHTTPServer]:
    servers = []
    for port in SERVICE_PORTS:
        server = http.server.ThreadingHTTPServer(("127.0.0.1", port), DummyHandler)
        threading.Thread(target=server.serve_forever, daemon=True).start()
        servers.append(server)
    return servers


def make_onion_dir(base: Path) -> None:
    hosts = {
        "panel": "p" * 56,
        "vaultwarden": "v" * 56,
        "privatebin": "b" * 56,
        "searxng": "s" * 56,
        "freshrss": "f" * 56,
        "linkding": "l" * 56,
    }
    for service, prefix in hosts.items():
        directory = base / service
        directory.mkdir(parents=True, exist_ok=True)
        (directory / "hostname").write_text(prefix + ".onion\n", encoding="utf-8")


def wait_http(url: str, timeout: float = 15.0) -> None:
    deadline = time.time() + timeout
    while time.time() < deadline:
        try:
            with urllib.request.urlopen(url, timeout=1) as response:
                if response.status == 200:
                    return
        except Exception:
            time.sleep(0.3)
    raise RuntimeError(f"Server nicht erreichbar: {url}")


def free_port() -> int:
    with socket.socket() as sock:
        sock.bind(("127.0.0.1", 0))
        return sock.getsockname()[1]


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--port", type=int, default=0)
    args = parser.parse_args()

    tmp = Path(tempfile.mkdtemp(prefix="onionhafen-mobile-"))
    onion_dir = tmp / "onion"
    onion_dir.mkdir()
    make_onion_dir(onion_dir)

    servers = start_dummy_servers()
    port = args.port or free_port()
    env = os.environ.copy()
    env.update(
        {
            "ONIONHAFEN_ONION_DIR": str(onion_dir),
            "ONIONHAFEN_LAN_HOST": "10.120.9.42",
            "ONIONHAFEN_PANEL_PORT": str(port),
            "ONIONHAFEN_SNOWFLAKE_ENABLED": "1",
            "PYTHONDONTWRITEBYTECODE": "1",
        }
    )
    proc = subprocess.Popen(
        [
            sys.executable,
            "-m",
            "uvicorn",
            "app.main:app",
            "--app-dir",
            str(ROOT / "app"),
            "--host",
            "127.0.0.1",
            "--port",
            str(port),
            "--log-level",
            "warning",
        ],
        cwd=str(ROOT),
        env=env,
        stdout=subprocess.DEVNULL,
        stderr=subprocess.STDOUT,
    )

    failures: list[str] = []
    checks = 0

    def check(condition: bool, label: str) -> None:
        nonlocal checks
        checks += 1
        status = "OK  " if condition else "FAIL"
        print(f"  [{status}] {label}")
        if not condition:
            failures.append(label)

    try:
        wait_http(f"http://127.0.0.1:{port}/health")
        SHOTS.mkdir(parents=True, exist_ok=True)

        with sync_playwright() as pw:
            browser = pw.chromium.launch()
            for width in WIDTHS:
                context = browser.new_context(
                    viewport={"width": width, "height": 900},
                    device_scale_factor=3,
                    is_mobile=True,
                    has_touch=True,
                    user_agent=(
                        "Mozilla/5.0 (Linux; Android 14; Pixel 8) AppleWebKit/537.36 "
                        "(KHTML, like Gecko) Chrome/130.0 Mobile Safari/537.36"
                    ),
                )
                page = context.new_page()
                page.goto(f"http://127.0.0.1:{port}/", wait_until="networkidle")
                page.wait_for_selector(".service-card", timeout=10000)

                metrics = page.evaluate(
                    """() => {
                        const doc = document.documentElement;
                        const body = document.body;
                        window.scrollTo(200, 0);
                        const scrollX = window.scrollX;
                        const overflow = [];
                        for (const el of document.querySelectorAll('body *')) {
                            const style = getComputedStyle(el);
                            if (style.display === 'none' || style.visibility === 'hidden') continue;
                            const r = el.getBoundingClientRect();
                            if (r.width === 0 && r.height === 0) continue;
                            // Innerhalb gewollter horizontaler Scroller erlaubt
                            let p = el.parentElement, inScroller = false;
                            while (p) {
                                const ps = getComputedStyle(p);
                                if ((ps.overflowX === 'auto' || ps.overflowX === 'scroll') && p.scrollWidth > p.clientWidth) { inScroller = true; break; }
                                p = p.parentElement;
                            }
                            if (inScroller) continue;
                            if (r.right > window.innerWidth + 0.5 || r.left < -0.5) {
                                overflow.push({tag: el.tagName, cls: el.className && String(el.className).slice(0, 60), left: Math.round(r.left), right: Math.round(r.right)});
                            }
                        }
                        const smallInputs = [];
                        for (const el of document.querySelectorAll('input, select, textarea')) {
                            const st = getComputedStyle(el);
                            if (st.display === 'none' || st.visibility === 'hidden') continue;
                            const r = el.getBoundingClientRect();
                            if (r.width === 0 && r.height === 0) continue;
                            if (parseFloat(st.fontSize) < 16) smallInputs.push({tag: el.tagName, fontSize: st.fontSize});
                        }
                        const root = getComputedStyle(doc);
                        return {
                            docScrollW: doc.scrollWidth,
                            bodyScrollW: body.scrollWidth,
                            innerW: window.innerWidth,
                            scrollX,
                            overflow,
                            smallInputs,
                            overflowX: root.overflowX,
                            overscrollX: root.overscrollBehaviorX,
                            cards: document.querySelectorAll('.service-card').length,
                            onionReady: document.body.innerText.includes('.onion') || document.body.innerText.includes('Onion '),
                            text: document.body.innerText.slice(0, 300),
                        };
                    }"""
                )

                check(metrics["docScrollW"] <= metrics["innerW"] + 0.5, f"{width}px: documentElement.scrollWidth <= innerWidth ({metrics['docScrollW']} <= {metrics['innerW']})")
                check(metrics["bodyScrollW"] <= metrics["innerW"] + 0.5, f"{width}px: body.scrollWidth <= innerWidth ({metrics['bodyScrollW']})")
                check(metrics["scrollX"] == 0, f"{width}px: kein horizontales Scrollen (scrollX={metrics['scrollX']})")
                check(not metrics["overflow"], f"{width}px: keine überlaufenden Elemente {metrics['overflow'][:3] if metrics['overflow'] else ''}")
                check(not metrics["smallInputs"], f"{width}px: alle Eingabefelder >= 16px {metrics['smallInputs']}")
                check(metrics["overflowX"] == "clip", f"{width}px: html overflow-x=clip (ist {metrics['overflowX']})")
                check(metrics["overscrollX"] == "none", f"{width}px: html overscroll-behavior-x=none (ist {metrics['overscrollX']})")
                check(metrics["cards"] == 5, f"{width}px: 5 Service-Karten (sind {metrics['cards']})")

                if width in (320, 390):
                    path = SHOTS / f"panel-{width}.png"
                    page.screenshot(path=str(path), full_page=True)
                    print(f"  Screenshot: {path}")

                if width == 390:
                    # Copy-Button und Statusanzeige funktional prüfen
                    button = page.locator(".service-card .copy-btn").first
                    button.click()
                    page.wait_for_timeout(200)
                    check(button.inner_text() in ("Kopiert!", "Für Tor kopieren"), "390px: Copy-Button klickbar")
                    status_text = page.locator(".summary-strip").inner_text()
                    check("online" in status_text, f"390px: Statuszeile zeigt online ({status_text!r})")
                    check("5/5" in status_text, f"390px: alle 5 Dienste online ({status_text!r})")
                    # Onboarding im LAN-Modus
                    body_text = page.inner_text("body")
                    check("noch nicht anonym" in body_text.lower(), "390px: LAN-Modus kennzeichnet sich als nicht anonym")
                    check("So kommst du anonym ins Tor" in body_text, "390px: Onboarding-Überschrift vorhanden")
                    check("Tor Browser installieren" in body_text, "390px: Schritt 1 Tor Browser installieren")
                    check("Tor Browser herunterladen" in body_text, "390px: Download-Button Tor Browser")
                    check("Im Tor Browser öffnen" in body_text, "390px: Schritt 3 im Tor Browser öffnen")
                    check("kein Marktplatz" in body_text, "390px: Hinweis sicher & legal vorhanden")
                    check(page.locator('a[href*=".onion"]').count() == 0, "390px: LAN-Modus hat keine klickbaren .onion-Links")
                    check(
                        page.locator('a[href*="torproject.org/de/download"]').count() >= 1,
                        "390px: offizieller Tor-Browser-Download-Link",
                    )

                context.close()
            browser.close()

            # Tor-Modus simulieren: Hostname endet auf .onion, wird lokal aufgelöst.
            tor_browser = pw.chromium.launch(
                args=["--host-resolver-rules=MAP testpanel.onion 127.0.0.1"]
            )
            tor_ctx = tor_browser.new_context(
                viewport={"width": 390, "height": 900},
                device_scale_factor=3,
                is_mobile=True,
                has_touch=True,
            )
            tor_page = tor_ctx.new_page()
            tor_page.goto(f"http://testpanel.onion:{port}/", wait_until="networkidle")
            tor_page.wait_for_selector(".service-card", timeout=10000)
            tor_text = tor_page.inner_text("body")
            tor_metrics = tor_page.evaluate(
                """() => ({
                    docW: document.documentElement.scrollWidth,
                    innerW: window.innerWidth,
                    bodyW: document.body.scrollWidth,
                })"""
            )
            check("Du bist bereits anonym im Hafen" in tor_text, "Tor-Modus: Anonym-Bestätigung sichtbar")
            check("Über Tor verbunden" in tor_text, "Tor-Modus: Tor-Verbindungsstatus sichtbar")
            check("noch nicht anonym" not in tor_text.lower(), "Tor-Modus: kein LAN-Warnhinweis")
            check("LAN-Adresse dieses Panels" not in tor_text, "Tor-Modus: LAN-Details ausgeblendet")
            check("10.120.9.42" not in tor_text, "Tor-Modus: keine LAN-IP im Text")
            check(tor_page.locator('a[href*=".onion"]').count() == 5, "Tor-Modus: 5 klickbare Onion-Dienstlinks")
            check("Im LAN öffnen" not in tor_text, "Tor-Modus: keine LAN-Öffnen-Buttons")
            check(tor_metrics["docW"] <= tor_metrics["innerW"] + 0.5, "Tor-Modus 390px: kein horizontaler Overflow")
            check(tor_metrics["bodyW"] <= tor_metrics["innerW"] + 0.5, "Tor-Modus 390px: body ohne Overflow")
            tor_page.screenshot(path=str(SHOTS / "panel-tor-390.png"), full_page=True)
            print(f"  Screenshot: {SHOTS / 'panel-tor-390.png'}")
            tor_ctx.close()
            tor_browser.close()
    finally:
        proc.terminate()
        try:
            proc.wait(timeout=5)
        except subprocess.TimeoutExpired:
            proc.kill()
        for server in servers:
            server.shutdown()
            server.server_close()
        shutil.rmtree(tmp, ignore_errors=True)

    print(f"\n{checks - len(failures)}/{checks} Checks grün")
    if failures:
        print("Fehlgeschlagen:")
        for item in failures:
            print(" -", item)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main())
