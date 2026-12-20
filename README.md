# 🧅 OnionHafen (OnionServer)

**Ein LXC. Ein Tor. Dein privater Hafen.**

OnionHafen bündelt das komplette Privatsphäre-Paket in **einem** unprivilegierten
Proxmox-LXC (Debian 13): Tor-Onion-Gateway, Passwort-Tresor, verschlüsselter
Pastebin, private Meta-Suche (ausgehend über Tor), RSS-Reader, Lesezeichen und
optional einen Snowflake-Proxy – plus Status-Panel mit allen `.onion`-Adressen.

Kein Port-Forwarding, keine öffentliche IP, keine externe Cloud. Die Dienste sind
im LAN und über Tor erreichbar; die `.onion`-Adressen werden beim ersten Start
von Tor erzeugt.

## Ist das legal? – Ja, und was ist das genau?

**Kurz: OnionHafen ist völlig legal – ein privater, anonymer Ort für deine eigenen
Dienste.**

- **Tor und `.onion`-Dienste sind legal:** In Deutschland und der EU darf jeder
  Tor und den Tor Browser nutzen und Hidden Services betreiben. Tor wird von
  Journalisten, NGOs, Behörden und Unternehmen für Datenschutz und
  Zensurumgehung eingesetzt.
- **Kein Marktplatz, kein Exit-Node, kein fremder Inhalt:** OnionHafen ist kein
  Darknet-Marktplatz und kein Ausgangsknoten (Exit-Relay) für fremden
  Internetverkehr. Hier laufen nur deine eigenen Dienste (Passwörter, Notizen,
  RSS, Lesezeichen, Suche). Die Dienste sind durch Passwörter geschützt; die
  `.onion`-Adressen sind kryptografische Schlüssel und nicht öffentlich im
  Internet auffindbar.
- **Was Snowflake macht:** Der optionale Snowflake-Proxy stellt einen kleinen
  Teil deiner Bandbreite bereit, damit Menschen in zensierten Netzen überhaupt
  eine Verbindung ins Tor bekommen – auch das ist legal und Teil des offiziellen
  Tor-Netzwerks.
- **Verantwortung bleibt bei dir:** Du entscheidest, wem du eine `.onion`-Adresse
  gibst und welche Inhalte du in deinen Diensten speicherst. Für illegale Inhalte
  in deinen Accounts bist du selbst verantwortlich – wie bei jedem selbst
  gehosteten Dienst.

## One-Liner (auf dem Proxmox-Host als root)

```bash
bash -c "$(wget --no-cache -qLO - https://raw.githubusercontent.com/HatchetMan111/OnionServer/main/install/onionhafen.sh)"
```

Was das Script macht: prüft Community-/Systemvoraussetzungen, lädt das
Debian-13-Template, legt einen unprivilegierten LXC an (Default 4 vCPU, 4096 MB
RAM, 16 GB Disk), installiert Tor + Docker CE im Container, startet den
Docker-Stack, richtet die Hidden Services und das Panel ein und verifiziert
alles per HTTP- und Onion-Check.

**Mit Optionen** (direkt hinter dem schließenden Anführungszeichen):

```bash
... " --id 119 --ip 10.120.1.60/24 --gateway 10.120.1.1 --no-snowflake
```

> Hinweis: `bash -c "$(wget …)" --update` funktioniert, weil das Script das
> `$0`-Verhalten von `bash -c` abfängt (erstes Argument nach dem Script-String
> landet sonst in `$0`).

## Was steckt drin?

| Dienst | Port (LAN) | Zweck | Tor |
|---|---|---|---|
| **Panel** (FastAPI + React) | 8484 | Status, Tor-Onboarding (LAN-Modus) bzw. Anonym-Bestätigung (Tor-Modus), `.onion`-Links, Copy-Buttons | eigener Hidden Service |
| **Vaultwarden** | 8200 | Bitwarden-kompatibler Passwort-Manager | eigener Hidden Service |
| **PrivateBin** | 8201 | E2E-verschlüsselter Pastebin (Dateien/Texte) | eigener Hidden Service |
| **SearXNG** | 8202 | Private Meta-Suche; **alle ausgehenden Anfragen über Tor-SOCKS** | eigener Hidden Service |
| **FreshRSS** | 8203 | RSS-Reader (SQLite, Auto-Cron, Admin vorangelegt) | eigener Hidden Service |
| **Linkding** | 8204 | Lesezeichen (SQLite, Admin vorangelegt) | eigener Hidden Service |
| **Snowflake-Proxy** (optional) | – | hilft Menschen in Zensurländern, ins Tor zu kommen | Teil des Tor-Netzwerks |
| **Tor** (nativ) | 9051 (Docker-Netz + Loopback; 9050 = Debian-Default Loopback) | Hidden Services + SOCKS-Proxy für SearXNG | – |

### Architektur

```
        LAN (optional)                          Tor Browser
   ┌──────────────────────┐                 ┌──────────────────────┐
   │ http://<CT-IP>:8484  │                 │ http://<xxx>.onion   │
   └──────────┬───────────┘                 └──────────┬───────────┘
              │                                        │
   ┌──────────▼────────────────────────────────────────▼───────────┐
   │  LXC „onionhafen" (Debian 13, unprivileged)                   │
   │                                                               │
   │  Tor-Daemon ── HiddenServiceDir /var/lib/tor/onion/<name>     │
   │    │  (6 Onions, group-readable für Panel-User)               │
   │    ├── :8484 Panel                                            │
   │    ├── :8200 Vaultwarden   ┐                                  │
   │    ├── :8201 PrivateBin    │  Docker Compose                  │
   │    ├── :8202 SearXNG ──────┼──▶ Tor-SOCKS 172.28.0.1:9051    │
   │    ├── :8203 FreshRSS      │                                  │
   │    └── :8204 Linkding      ┘                                  │
   │                                                               │
   │  FastAPI-Panel (systemd, User onionhafen, SupplementaryGroup  │
   │  debian-tor) liest Onion-Hostnames und prüft Health-Endpunkte │
   └───────────────────────────────────────────────────────────────┘
```

- **Tor-Binary:** Debian-Paket `tor`, Konfig-Drop-in
  `/etc/tor/torrc.d/90-onionhafen.conf` (wird bei `--update` neu erzeugt).
- **Docker-Netz:** festes Subnetz `172.28.0.0/24`, Gateway `172.28.0.1`;
  Tor lauscht für den SearXNG-SOCKS auf `0.0.0.0:9051` (der Debian-Default-`SocksPort 9050` bleibt zusätzlich nur auf Loopback), erlaubt per `SocksPolicy` nur
  `172.28.0.0/24` und `127.0.0.1/32`, alles andere wird abgelehnt.
- **SearXNG** nutzt `outgoing.proxies: socks5h://172.28.0.1:9051` – kein
  `using_tor_proxy`-Check, damit der Start nicht von `check.torproject.org`
  abhängt. Jede Engine-Anfrage läuft trotzdem durch Tor.
- **Daten** liegen in `/opt/onionhafen/data/` (Vaultwarden, PrivateBin,
  FreshRSS, Linkding), SearXNG-Konfig in `/opt/onionhafen/searxng/`.
- **Secrets** in `/opt/onionhafen/.env` (chmod 600, root). Zugangsdaten für
  FreshRSS/Linkding/Vaultwarden-Admin stehen in
  `/root/onionhafen-credentials.txt` (chmod 600) und werden bei der Installation
  einmal in der Zusammenfassung angezeigt.
- **Panel:** FastAPI + React/Vite (gebautes Bundle in `app/static/`, kein
  Node.js im Container nötig). Läuft gehärtet als systemd-Service mit
  `ProtectSystem=strict`, `NoNewPrivileges`, leerem `CapabilityBoundingSet`.
  Keine externen Skripte, Fonts oder Tracker im Frontend.

## Ressourcen

| Lastprofil | vCPU | RAM | Disk |
|---|---|---|---|
| empfohlen (5 Web-Apps + Tor + Panel) | 4 | 4096 MB | 16 GB |
| minimal (wenig Traffic, Snowflake aus) | 2 | 2048 MB | 12 GB |
| komfortabel (viele Feeds/Suchanfragen) | 4 | 4096–6144 MB | 20–24 GB |

Default: **4 vCPU, 4096 MB RAM, 1024 MB Swap, 16 GB Disk**. Storage wird
platzbewusst gewählt: Thin-Pools (`lvmthin`, `zfspool`, `btrfs`) zuerst, aber
nur wenn genügend freier Platz da ist; sonst `dir`/`lvm` oder der größte
verfügbare Storage mit Warnung.

## Nach dem Paste: Schritt für Schritt

1. **Abfragen** (interaktiv): CT-ID (Default: nächste freie), CPU, RAM, Disk,
   optionale statische IP + Gateway, Snowflake ja/nein, Root-Passwort
   (leer = generiert). Mit `--non-interactive` entfallen die Rückfragen.
2. **Template & Storage:** Debian-13-Template (arch-bewusst) laden/wählen,
   Storage platzbewusst wählen.
3. **Container:** unprivilegiert, `nesting=1,keyctl=1` (Docker), `onboot=1`,
   Hostname `onionhafen`, IP per DHCP oder statisch.
4. **In-Container-Setup:** Tor + Python 3 + Docker CE installieren, Quell-Archiv
   laden, Secrets generieren (nur beim ersten Lauf), Tor-Hidden-Services
   schreiben, Compose-Stack starten (`pull` + `up -d`), Panel-venv + systemd-Unit,
   auf alle Health-Endpunkte und 6 Onion-Adressen warten.
5. **Verifikation vom Host:** Panel-`/health`, Dienst-Ports 8200–8204, alle
   Container „running“, Onion-Dateien vorhanden und für den Panel-User lesbar.
6. **Zusammenfassung:** Panel-URL, alle `.onion`-Adressen, Root-Passwort und
   Zugangsdaten werden angezeigt.

### Erste Schritte mit Tor Browser (für Einsteiger)

**Was ist der Tor Browser?** Ein kostenloser Browser vom Tor Project, der deinen
Internetverkehr über das Tor-Netz leitet. Nur damit funktionieren `.onion`-Adressen.

1. **Tor Browser installieren** – offiziell und kostenlos unter
   [torproject.org/de/download](https://www.torproject.org/de/download/)
   (Windows, macOS, Linux, Android). Auf iPhone/iPad heißt die App **Onion
   Browser** (App Store). Nur die offizielle Tor-Project-Seite verwenden.
2. **Onion-Adresse holen** – die Adresse des Panels steht in der
   Installations-Zusammenfassung oder in der Ausgabe von `--status` (im Container
   unter `/var/lib/tor/onion/panel/hostname`). Im LAN-Modus zeigt das Panel die
   Adresse groß mit „Onion-Adresse kopieren“.
3. **Im Tor Browser öffnen** – Tor Browser starten (beim ersten Start
   „Verbinden“ klicken), oben in die Adressleiste einfügen, Enter drücken. Ab
   jetzt läuft alles über das Tor-Netz; deine echte IP ist vor dem Server
   verborgen. Adresse als Lesezeichen speichern.
4. **Dienste öffnen** – im Tor-Modus zeigt das Panel „Du bist bereits anonym im
   Hafen“ und pro Dienst „Im Tor öffnen“. Ein Klick öffnet den jeweiligen Dienst
   über seine eigene `.onion`-Adresse.
5. **Anmelden** – FreshRSS/Linkding: Benutzer `admin` + Passwort aus der
   Installations-Zusammenfassung bzw. `/root/onionhafen-credentials.txt` im
   Container. Vaultwarden: beim ersten Öffnen eigenen Account anlegen (im Tor
   Browser, da `.onion` ein sicherer Kontext ist). PrivateBin und SearXNG brauchen
   keinen Login.
6. **Sicher bleiben** – Passwörter nach dem ersten Login ändern;
   Vaultwarden-Signups nach dem ersten Account ggf. schließen
   (`VAULTWARDEN_SIGNUPS_ALLOWED=false` in `/opt/onionhafen/.env`, dann
   `--update`); `.onion`-Adressen nur an Vertrauenspersonen weitergeben.

> **Gut zu wissen – die zwei Modi des Panels:** Öffnest du das Panel über die
> LAN-Adresse (`http://<CT-IP>:8484`), bist du **nicht anonym**. Das Panel zeigt
> dann eine gelbe Schritt-für-Schritt-Anleitung „So kommst du anonym ins Tor“ mit
> Download-Link und Copy-Button und blendet klickbare Onion-Links aus. Öffnest du
> es über die `.onion`-Adresse im Tor Browser, zeigt es grün „Du bist bereits
> anonym im Hafen“ und blendet LAN-Adressen aus. Im Panel steht außerdem der
> Hinweis „Gut zu wissen: sicher & legal“ (kein Marktplatz, kein Exit-Node).

## Optionen

```
--id <CTID>          Container-ID (Default: nächste freie ID)
--hostname <Name>    Container-Hostname (Default: onionhafen)
--storage <Name>     Storage für rootfs (Default: automatisch)
--rootfs <GB>        Disk-Größe (Default: 16, min. 8)
--cores <N>          vCPU-Kerne (Default: 4)
--memory <MB>        RAM (Default: 4096, min. 2048)
--swap <MB>          Swap (Default: 1024)
--bridge <br>        Netzwerk-Bridge (Default: vmbr0)
--ip <CIDR|dhcp>     Statische IP (z. B. 10.0.0.50/24) oder dhcp
--gateway <IP>       Gateway (nur bei statischer IP)
--password <PW>      Root-Passwort des Containers (Default: generiert)
--port <Port>        Panel-Port (Default: 8484, 1024–65535)
--tz <Zeitzone>      Zeitzone (Default: Europe/Berlin)
--no-snowflake       Snowflake-Proxy aus
--update             Bestehende Installation aktualisieren
--status             Status, Onion-Adressen und URLs anzeigen
--uninstall          Container stoppen und löschen
--force              Vorhandenen OnionHafen-Container löschen und neu anlegen
--non-interactive    Keine Rückfragen (Env/Defaults)
--yes | -y           Rückfragen automatisch mit Ja beantworten
--debug              Voller bash-x-Trace
-h | --help          Hilfe
```

Umgebungsvariablen: `CTID`, `CT_HOSTNAME`, `CT_STORAGE`/`STORAGE`,
`CT_ROOTFS`/`DISK`, `CT_CORES`/`CPU`, `CT_MEMORY`/`RAM`, `CT_SWAP`,
`CT_BRIDGE`/`BRIDGE`, `CT_IP`/`STATIC_IP`, `CT_GATEWAY`/`GATEWAY`,
`CT_PASSWORD`, `PANEL_PORT`/`PORT`, `SNOWFLAKE_ENABLED`, `TZ_NAME`.

## Update, Status, Deinstall

```bash
# Update: neuen Code + Images, Daten/Secrets/Onion-Adressen bleiben erhalten
bash -c "$(wget --no-cache -qLO - https://raw.githubusercontent.com/HatchetMan111/OnionServer/main/install/onionhafen.sh)" --update

# Status (IP, Onion-Adressen, Tor/Panel/Container)
... --status

# Deinstallieren (fragt nach; mit --yes ohne Rückfrage)
... --uninstall
```

- **Update-Verhalten:** `.env` (Secrets, Ports, Image-Tags) bleibt erhalten;
  `docker compose pull` + `up -d` aktualisiert die Images; Panel-Code und
  Compose-/Tor-Dateien werden erneuert; SearXNG-`settings.yml` wird aus
  `deploy/searxng-settings.yml` neu erzeugt (Secret bleibt aus `.env`).
  Eigene SearXNG-Anpassungen daher im Template bzw. separat dokumentieren.
- **Onion-Adressen bleiben stabil**, weil die Schlüssel unter
  `/var/lib/tor/onion/<name>/` liegen.
- **Port/Snowflake nachträglich ändern:** in `/opt/onionhafen/.env`
  `PANEL_PORT` bzw. `SNOWFLAKE_ENABLED` anpassen, dann `--update`.
- **Backup:** vor Updates idealerweise `pct snapshot <CTID> pre-update` oder
  Backup der Daten unter `/opt/onionhafen/` und `/var/lib/tor/onion/`.

## Sicherheit & Stolpersteine auf LXC

- **Unprivilegiert** mit `nesting=1,keyctl=1` – Docker in LXC braucht das;
  kein `privileged`.
- **Kein Port-Forwarding** im Router für 8200–8204/8484 nötig – Tor-Hidden-
  Services funktionieren ausgehend. Wenn LAN-Zugriff nicht gewünscht ist,
  Firewall-Regeln im CT/Router setzen; die Dienste lauschen im LAN.
- **Tor-Bootstrap blockiert?** Manche Netze (Firewalls, Filter) blockieren
  ausgehende Verbindungen zu Tor-Relays. Der Installer wartet kurz und warnt,
  wenn kein `Bootstrapped 100%` erreicht wird; die Dienste laufen dann im LAN,
  die `.onion`-Adressen sind aber erst nach erfolgreichem Bootstrap erreichbar
  (ggf. Bridges in Tor konfigurieren). Test: `pct exec <CTID> -- journalctl -u
  tor@default -n 30 --no-pager | grep Bootstrapped`.
- **Tor-SOCKS** lauscht auf `0.0.0.0:9051` (plus Debian-Default 9050 lokal), ist aber per `SocksPolicy` auf
  Docker-Netz + Loopback beschränkt (alles andere `reject *`). Nicht ohne
  Policy betreiben.
- **`HiddenServiceDirGroupReadable` + `DataDirectoryGroupReadable`**: Tor legt
  die Hostnamen (640) und Verzeichnisse (750) group-lesbar für `debian-tor` ab;
  der Panel-User `onionhafen` ist in dieser Gruppe und liest nur die
  `.onion`-Hostnamen – die Secret-Keys bleiben 600 und für ihn unlesbar.
- **Vaultwarden im LAN-HTTP:** Web-Crypto braucht einen sicheren Kontext –
  deshalb `.onion` im Tor Browser nutzen (oder eigenes HTTPS davor).
- **Snowflake-Proxy** braucht ausgehendes UDP (WebRTC); in manchen Netzen
  blockiert → Container läuft dann eventuell nicht/leer. Optional mit
  `--no-snowflake` oder in `.env` deaktivieren.
- **SearXNG über Tor:** einzelne Engines können langsam sein oder
  CAPTCHAs/Blocks liefern (Tor-Exit-IPs werden oft geblockt). Das ist normal;
  die Suchanfragen verlassen den Container ausschließlich über Tor.
- **DNS in LXC:** Der Installer prüft DNS 3× und setzt bei Bedarf feste
  Nameserver (Host-DNS + 1.1.1.1/9.9.9.9). Ausgehendes TCP/UDP 53 muss erlaubt
  sein.
- **Zeit:** Container-Zeitzone wird gesetzt (`Europe/Berlin` oder `--tz`), Tor
  braucht halbwegs korrekte Uhrzeit.
- **Ressourcen:** Alle 6 Container + Tor + Panel laufen dauerhaft; 4 GB RAM ist
  bequem, 2 GB nur mit wenig Last. Disk wächst mit Vaultwarden-Dateien,
  FreshRSS-Artikeln und Linkding-Snapshots.
- **Rechtliches / Missbrauch:** Ein Exit-Relay ist **nicht** enthalten und wird
  bewusst nicht angeboten (Abuse-Aufwand). Hidden Services und Snowflake-Proxy
  sind unkritisch; Dienste sollten trotzdem nicht als offene Relays für
  Fremde missbraucht werden – Zugangsdaten schützen.

## Entwicklung & Tests

```bash
# Panel-Tests (FastAPI)
python3 -m venv .venv && .venv/bin/pip install -r requirements-dev.txt
PYTEST_DISABLE_PLUGIN_AUTOLOAD=1 .venv/bin/python -m pytest -q tests/test_panel.py

# Mobile-Check (Playwright/Chromium, 320–430 px, Overflow/Schrift/Screenshots)
python3 tests/mobile_check.py

# Installer-Harness (Mock-Proxmox, unshare-Namespace)
bash harness/run.sh

# Syntax & Lint
bash -n install/onionhafen.sh install/onionhafen-inner.sh
shellcheck -S warning install/onionhafen.sh install/onionhafen-inner.sh
```

Frontend neu bauen (falls `web/` geändert):

```bash
cd web && npm install && npm run build   # schreibt app/static/
```

### Teststand

- Panel-`pytest`: 6/6 grün
- Mobile-Check (lokal): 68/68 Checks grün (320/360/375/390/414/430 px, inkl.
  LAN-Onboarding, „sicher & legal“-Hinweis und Tor-Modus-Simulation mit `.onion`-Hostname)
- Mock-Harness: 138/138 Assertions grün (inkl. PTY-Tests für die interaktiven
  Abfragen, Update-Rückfrage und Uninstall-Bestätigung)
- **Live-Test auf ProxSmartHome:** CT 119 `onionhafen` @ `10.120.1.231:8484`
  - Kompletter User-Durchlauf **direkt über den öffentlichen One-Liner**
    (`https://raw.githubusercontent.com/HatchetMan111/OnionServer/main/install/onionhafen.sh`):
    interaktive Abfragen (ID, CPU, RAM, Disk, IP, Snowflake, Root-Passwort),
    frische Installation (Installer, Inner-Script und Quell-Archiv von
    Raw/Codeload geladen; Storage-Auto-Fallback: Thin-Pool zu voll → `local`),
    `--status`, `--update` (Root-Passwort wird nicht erneut angezeigt,
    Ressourcen aus der CT-Config) und Reboot-Test: **grün**
    (Panel-Health 200, 6/6 Onion-Adressen, Onion-Adressen über Reboot/Update
    stabil, 5/5 Web-Dienste online, Live-Panel in Chromium Desktop + 390 px
    ohne Overflow/Konsolenfehler, Vaultwarden/FreshRSS/Linkding/PrivateBin/
    SearXNG-Container laufen, FreshRSS-User `admin` und Linkding-Superuser
    `admin` automatisch angelegt, SearXNG erreicht den Tor-SOCKS unter
    `172.28.0.1:9051`, LAN-Zugriff auf Port 9051 wird per `SocksPolicy`
    abgelehnt).
  - **Panel-UX (Update 20.12.2026):** LAN-Modus zeigt live das Onboarding
    „So kommst du anonym ins Tor“ (Download-Link, Copy-Button, keine klickbaren
    `.onion`-Links); Tor-Modus (per `.onion`-Hostname simuliert) zeigt „Du bist
    bereits anonym im Hafen“ und blendet LAN-Adressen aus – live in Chromium
    Desktop + 390 px ohne Overflow/Konsolenfehler geprüft.
  - **Einschränkung der Live-Umgebung:** Im Netz von ProxSmartHome werden
    ausgehende Verbindungen zu Tor-Relays blockiert (Host-seitig getestet:
    TCP-Timeouts zu mehreren Relays auf 443/9000/9001; Tor bleibt bei
    „Bootstrapped 5%“ stehen). Der Installer erkennt das und gibt eine Warnung
    aus; Onion-Adressen werden lokal erzeugt, sind in diesem Netz aber nicht
    erreichbar, und SearXNG kann ohne Tor-Circuit nicht suchen. Auf einem
    Anschluss ohne Tor-Block (oder mit konfigurierten Bridges) funktionieren
    die Onion-Dienste; die lokale Zustellung/SOCKS-Kette ist geprüft.

## Repo-Layout

```
install/onionhafen.sh          Host-Installer (One-Liner-Ziel)
install/onionhafen-inner.sh    In-Container-Setup
app/main.py                    FastAPI-Panel
app/static/                    gebautes React-Frontend
web/                           React/Vite-Quellen
deploy/docker-compose.yml      Compose-Stack
deploy/searxng-settings.yml    SearXNG-Template
deploy/onionhafen-panel.service systemd-Unit (Panel)
harness/run.sh                 Mock-Harness
harness/pty_drive.py           PTY-Treiber für interaktive Harness-Tests
tests/test_panel.py            Panel-Tests
tests/mobile_check.py          Mobile-Check
```

## Lizenz

MIT – siehe [LICENSE](LICENSE). Die gebündelten Upstream-Projekte (Tor,
Vaultwarden, PrivateBin, SearXNG, FreshRSS, Linkding, Snowflake) stehen unter
ihren jeweiligen Lizenzen.
