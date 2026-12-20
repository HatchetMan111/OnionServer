import React, { useEffect, useState } from 'react';
import { fetchStatus } from './api.js';

const ICON_PATHS = {
  lock: (
    <>
      <rect x="5" y="11" width="14" height="10" rx="2.2" />
      <path d="M8 11V8a4 4 0 0 1 8 0v3" />
      <path d="M12 15v2.5" />
    </>
  ),
  paste: (
    <>
      <rect x="6" y="4" width="12" height="17" rx="2.2" />
      <path d="M9 4.5h6V7H9z" />
      <path d="M9 11h6M9 14.5h6M9 18h4" />
    </>
  ),
  search: (
    <>
      <circle cx="11" cy="11" r="6.5" />
      <path d="m16 16 4.5 4.5" />
    </>
  ),
  rss: (
    <>
      <path d="M5 11a8 8 0 0 1 8 8" />
      <path d="M5 5a14 14 0 0 1 14 14" />
      <circle cx="6" cy="18" r="1.4" fill="currentColor" stroke="none" />
    </>
  ),
  bookmark: (
    <>
      <path d="M7 4h10v16l-5-3.2L7 20z" />
    </>
  ),
  onion: (
    <>
      <path d="M12 2.8c3 3.2 5 6.3 5 10.1a5 5 0 0 1-10 0c0-3.8 2-6.9 5-10.1Z" />
      <path d="M12 8.2c1.2 1.6 2 3.1 2 4.8a2 2 0 0 1-4 0c0-1.7.8-3.2 2-4.8Z" />
      <path d="M12 2.8v-1" />
    </>
  ),
  snowflake: (
    <>
      <path d="M12 2.5v19M3.8 7.2l16.4 9.6M20.2 7.2 3.8 16.8" />
      <path d="m9.2 4.2 2.8 2 2.8-2M9.2 19.8l2.8-2 2.8 2M4.8 9.8l2.6-.6-.5-2.7M19.2 14.2l-2.6.6.5 2.7M4.8 14.2l2.6.6-.5 2.7M19.2 9.8l-2.6-.6.5-2.7" />
    </>
  ),
};

function Icon({ name, size = 24 }) {
  return (
    <svg
      className="icon"
      width={size}
      height={size}
      viewBox="0 0 24 24"
      fill="none"
      stroke="currentColor"
      strokeWidth="1.7"
      strokeLinecap="round"
      strokeLinejoin="round"
      aria-hidden="true"
    >
      {ICON_PATHS[name] || ICON_PATHS.onion}
    </svg>
  );
}

function onionHost(url) {
  try {
    return new URL(url).hostname;
  } catch {
    return url;
  }
}

async function copyToClipboard(text) {
  try {
    if (navigator.clipboard && window.isSecureContext) {
      await navigator.clipboard.writeText(text);
      return true;
    }
  } catch {
    // Fallback unten (LAN-HTTP ist kein Secure Context)
  }
  try {
    const area = document.createElement('textarea');
    area.value = text;
    area.setAttribute('readonly', '');
    area.style.position = 'fixed';
    area.style.top = '-1000px';
    area.style.fontSize = '16px';
    document.body.appendChild(area);
    area.select();
    const ok = document.execCommand('copy');
    document.body.removeChild(area);
    return ok;
  } catch {
    return false;
  }
}

function CopyButton({ text, label = 'Kopieren', onCopied, primary = false }) {
  const [copied, setCopied] = useState(false);

  const handleClick = async () => {
    const ok = await copyToClipboard(text);
    setCopied(true);
    onCopied?.(ok);
    window.setTimeout(() => setCopied(false), 1600);
  };

  return (
    <button
      type="button"
      className={`copy-btn${primary ? ' copy-primary' : ''}`}
      onClick={handleClick}
      aria-label={`${label}: ${text}`}
    >
      {copied ? 'Kopiert!' : label}
    </button>
  );
}

function StatusChip({ online, labelOnline = 'online', labelOffline = 'offline' }) {
  return (
    <span className={`status-chip ${online ? 'is-ok' : 'is-down'}`}>
      <span className="dot" aria-hidden="true" />
      {online ? labelOnline : labelOffline}
    </span>
  );
}

function ServiceCard({ service, viaTor }) {
  const host = service.onion_url ? onionHost(service.onion_url) : null;
  return (
    <article className="card service-card">
      <div className="service-head">
        <div className="service-icon" aria-hidden="true">
          <Icon name={service.icon} />
        </div>
        <div className="service-title">
          <h2>{service.name}</h2>
          <p className="tagline">{service.tagline}</p>
        </div>
        <StatusChip online={service.online} />
      </div>
      <p className="description">{service.description}</p>

      {service.hint ? <p className="hint">{service.hint}</p> : null}

      <div className="actions">
        {viaTor ? (
          service.onion_url ? (
            <a className="btn btn-primary" href={service.onion_url} target="_blank" rel="noopener noreferrer">
              Im Tor öffnen
            </a>
          ) : (
            <span className="btn btn-disabled" aria-disabled="true">
              Onion startet …
            </span>
          )
        ) : service.lan_url ? (
          <a className="btn btn-ghost" href={service.lan_url} target="_blank" rel="noopener noreferrer">
            Im LAN öffnen (nicht anonym)
          </a>
        ) : null}
      </div>

      {host ? (
        <div className="onion-row">
          <code className="onion-host" title={host}>
            {host}
          </code>
          {viaTor ? (
            <CopyButton text={host} label="Kopieren" />
          ) : (
            <CopyButton text={host} label="Für Tor kopieren" primary />
          )}
        </div>
      ) : (
        <div className="onion-row onion-pending">
          <span className="onion-host">.onion-Adresse wird erzeugt …</span>
        </div>
      )}
    </article>
  );
}

function AccessCard({ data, viaTor }) {
  const panel = data.panel || {};
  const host = panel.onion_url ? onionHost(panel.onion_url) : null;
  const onionReady = data.tor?.onions_ready ?? 0;
  const onionTotal = data.tor?.onions_total ?? 0;

  if (viaTor) {
    return (
      <section className="card access-card access-card-tor" aria-labelledby="access-title">
        <span className="eyebrow eyebrow-ok">Tor-Modus · anonym verbunden</span>
        <div className="access-main">
          <div className="service-icon brand-icon" aria-hidden="true">
            <Icon name="onion" size={28} />
          </div>
          <div>
            <h2 id="access-title">Du bist bereits anonym im Hafen</h2>
            <p className="description">
              Du erreichst diese Seite über das Tor-Netz. Deine IP-Adresse und dein Standort bleiben vor dem Server
              verborgen; die Verbindung ist Ende-zu-Ende verschlüsselt. Öffne unten einen Dienst oder speichere diese
              Adresse als Lesezeichen.
            </p>
          </div>
        </div>

        {host ? (
          <div className="access-onion">
            <code className="onion-host">{host}</code>
            <CopyButton text={host} label="Onion-Adresse kopieren" />
          </div>
        ) : (
          <p className="onion-pending">Die Onion-Adresse des Panels wird noch erzeugt …</p>
        )}

        <div className="access-meta">
          <span className="meta-pill meta-ok">
            <Icon name="onion" size={16} /> Über Tor verbunden
          </span>
          <span className="meta-pill">
            {onionReady}/{onionTotal} Onions aktiv
          </span>
          <span className={`meta-pill ${data.snowflake?.enabled ? 'meta-ok' : 'meta-muted'}`}>
            <Icon name="snowflake" size={16} /> Snowflake-Proxy {data.snowflake?.enabled ? 'aktiv' : 'aus'}
          </span>
        </div>
      </section>
    );
  }

  return (
    <section className="card access-card access-card-onboard" aria-labelledby="access-title">
      <span className="eyebrow eyebrow-warn">LAN-Modus · noch nicht anonym</span>
      <div className="access-main">
        <div className="service-icon brand-icon" aria-hidden="true">
          <Icon name="onion" size={28} />
        </div>
        <div>
          <h2 id="access-title">So kommst du anonym ins Tor</h2>
          <p className="description">
            Du bist gerade über das lokale Netz verbunden – das ist nur für Einrichtung und Test. Für den anonymen
            Zugang brauchst du den Tor Browser. In drei Schritten bist du drin:
          </p>
        </div>
      </div>

      <ol className="onboard-steps">
        <li>
          <span className="step-num">1</span>
          <div>
            <strong>Tor Browser installieren (kostenlos)</strong>
            <span>
              Offiziell und gratis beim Tor Project:{' '}
              <a href="https://www.torproject.org/de/download/" target="_blank" rel="noopener noreferrer">
                torproject.org/de/download
              </a>
              . PC/Mac/Linux: „Tor Browser“ · Android: „Tor Browser“ · iPhone/iPad: „Onion Browser“.
            </span>
            <a
              className="btn btn-ghost btn-small"
              href="https://www.torproject.org/de/download/"
              target="_blank"
              rel="noopener noreferrer"
            >
              Tor Browser herunterladen
            </a>
          </div>
        </li>
        <li>
          <span className="step-num">2</span>
          <div>
            <strong>Diese Onion-Adresse kopieren</strong>
            <span>
              Das ist die verschlüsselte Adresse deines Hafens. Sie funktioniert nur im Tor Browser – nicht in Chrome,
              Safari oder Firefox.
            </span>
            {host ? (
              <div className="access-onion">
                <code className="onion-host">{host}</code>
                <CopyButton text={host} label="Onion-Adresse kopieren" />
              </div>
            ) : (
              <p className="onion-pending">Die Onion-Adresse des Panels wird noch erzeugt …</p>
            )}
          </div>
        </li>
        <li>
          <span className="step-num">3</span>
          <div>
            <strong>Im Tor Browser öffnen</strong>
            <span>
              Tor Browser starten → oben in die Adressleiste einfügen → Enter drücken. Fertig: Dein Zugriff verlässt
              das Tor-Netz nicht, deine echte IP bleibt verborgen. Speichere die Adresse als Lesezeichen.
            </span>
          </div>
        </li>
      </ol>

      <details className="lan-details">
        <summary>LAN-Adresse dieses Panels (nur lokal, nicht anonym)</summary>
        <p>
          <code>{panel.lan_url || '–'}</code> – dieser Zugang läuft nicht über Tor und ist nicht verschlüsselt. Er ist
          nur für Einrichtung und Tests im Heimnetz gedacht.
        </p>
      </details>

      <div className="access-meta">
        <span className="meta-pill">
          {onionReady}/{onionTotal} Onions aktiv
        </span>
        <span className="meta-pill meta-warn">Noch nicht über Tor</span>
        <span className={`meta-pill ${data.snowflake?.enabled ? 'meta-ok' : 'meta-muted'}`}>
          <Icon name="snowflake" size={16} /> Snowflake-Proxy {data.snowflake?.enabled ? 'aktiv' : 'aus'}
        </span>
      </div>
    </section>
  );
}

function InfoCard() {
  return (
    <section className="card info-card" aria-labelledby="info-title">
      <h2 id="info-title">Gut zu wissen: sicher &amp; legal</h2>
      <ul className="info-list">
        <li>
          <strong>Was ist OnionHafen?</strong> Ein privater, anonymer Ort für deine eigenen Dienste – nur für dich und
          Menschen, denen du eine Onion-Adresse gibst. Kein Marktplatz, kein Exit-Node und keine fremden Inhalte.
        </li>
        <li>
          <strong>Ist Tor legal?</strong> Ja. Tor und Onion-Dienste sind in Deutschland und der EU völlig legal und
          werden von Journalisten, NGOs und Unternehmen für Datenschutz genutzt. Der Tor Browser ist kostenlos und
          offiziell beim Tor Project erhältlich.
        </li>
        <li>
          <strong>Warum ist es sicher?</strong> Onion-Adressen sind kryptografische Schlüssel: Die Verbindung ist
          Ende-zu-Ende verschlüsselt und eindeutig. Im Tor Browser sieht der Server deine echte IP nicht – im
          LAN-Modus bist du dagegen nicht anonym.
        </li>
        <li>
          <strong>Zugangsdaten:</strong> FreshRSS und Linkding nutzen <code>admin</code> mit dem Passwort aus{' '}
          <code>/root/onionhafen-credentials.txt</code> im Container (steht auch in der Installations-Zusammenfassung).
          Bei Vaultwarden legst du beim ersten Öffnen einen eigenen Account an.
        </li>
      </ul>
    </section>
  );
}

export default function App() {
  const [data, setData] = useState(null);
  const [error, setError] = useState(null);
  const [loading, setLoading] = useState(true);
  const [reloadKey, setReloadKey] = useState(0);
  const viaTor = typeof window !== 'undefined' && window.location.hostname.endsWith('.onion');

  useEffect(() => {
    let alive = true;
    const run = async (refresh) => {
      try {
        const next = await fetchStatus({ refresh });
        if (!alive) return;
        setData(next);
        setError(null);
      } catch (err) {
        if (!alive) return;
        setError(err?.message || 'Status nicht erreichbar');
      } finally {
        if (alive) setLoading(false);
      }
    };
    run(true);
    const timer = window.setInterval(() => run(false), 15000);
    return () => {
      alive = false;
      window.clearInterval(timer);
    };
  }, [reloadKey]);

  const onlineCount = data ? data.services.filter((s) => s.online).length : 0;
  const serviceCount = data ? data.services.length : 0;
  const checkedTime = data?.checked_at
    ? new Date(data.checked_at).toLocaleTimeString('de-DE', { hour: '2-digit', minute: '2-digit', second: '2-digit' })
    : '';

  return (
    <div className="page">
      <div className="wrap">
        <header className="hero">
          <div className="brand">
            <div className="brand-mark" aria-hidden="true">
              <Icon name="onion" size={28} />
            </div>
            <div>
              <h1>OnionHafen</h1>
              <p>Dein privater, anonymer Hafen · ein LXC · ein Tor</p>
            </div>
          </div>
          <div className="hero-actions">
            <a
              className="link-quiet"
              href="https://check.torproject.org/"
              target="_blank"
              rel="noopener noreferrer"
            >
              Tor-Check
            </a>
            <button type="button" className="btn btn-ghost refresh-btn" onClick={() => setReloadKey((k) => k + 1)}>
              Aktualisieren
            </button>
          </div>
        </header>

        {error ? (
          <div className="banner-error" role="alert">
            Panel-Status konnte nicht geladen werden ({error}).{' '}
            <button type="button" className="inline-link" onClick={() => setReloadKey((k) => k + 1)}>
              Erneut versuchen
            </button>
          </div>
        ) : null}

        {loading && !data ? (
          <div className="loading" aria-live="polite">
            Lade Status …
          </div>
        ) : null}

        {data ? (
          <>
            <div className="summary-strip">
              <span className="meta-pill">
                <Icon name="onion" size={16} /> Onion {data.tor?.onions_ready ?? 0}/{data.tor?.onions_total ?? 0}
              </span>
              <span className={`meta-pill ${onlineCount === serviceCount ? 'meta-ok' : 'meta-muted'}`}>
                Dienste {onlineCount}/{serviceCount} online
              </span>
              <span className="meta-pill meta-muted">Stand {checkedTime || '–'}</span>
            </div>

            <AccessCard data={data} viaTor={viaTor} />

            <section aria-label="Dienste">
              <div className="services-grid">
                {(data.services || []).map((service) => (
                  <ServiceCard key={service.id} service={service} viaTor={viaTor} />
                ))}
              </div>
            </section>

            <InfoCard />

            <footer className="footer">
              <p>
                OnionHafen v{data.version} · kein Exit-Node · kein Marktplatz · keine externen Skripte, Fonts oder
                Tracker ·{' '}
                <a href="https://www.torproject.org/" target="_blank" rel="noopener noreferrer">
                  Tor Project
                </a>
              </p>
            </footer>
          </>
        ) : null}
      </div>
    </div>
  );
}
