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

function CopyButton({ text, label = 'Kopieren', onCopied }) {
  const [copied, setCopied] = useState(false);

  const handleClick = async () => {
    const ok = await copyToClipboard(text);
    setCopied(true);
    onCopied?.(ok);
    window.setTimeout(() => setCopied(false), 1600);
  };

  return (
    <button type="button" className="copy-btn" onClick={handleClick} aria-label={`${label}: ${text}`}>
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

function ServiceCard({ service }) {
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
        {service.onion_url ? (
          <a className="btn btn-primary" href={service.onion_url} target="_blank" rel="noopener noreferrer">
            Im Tor öffnen
          </a>
        ) : (
          <span className="btn btn-disabled" aria-disabled="true">
            Onion startet …
          </span>
        )}
        <a className="btn btn-ghost" href={service.lan_url} target="_blank" rel="noopener noreferrer">
          Im LAN öffnen
        </a>
      </div>

      {host ? (
        <div className="onion-row">
          <code className="onion-host" title={host}>
            {host}
          </code>
          <CopyButton text={host} label="Kopieren" />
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
  return (
    <section className="card access-card" aria-labelledby="access-title">
      <div className="access-main">
        <div className="service-icon brand-icon" aria-hidden="true">
          <Icon name="onion" size={28} />
        </div>
        <div>
          <h2 id="access-title">Dein Zugang zu diesem Hafen</h2>
          <p className="description">
            Diese Seite ist selbst als Tor-Onion-Dienst veröffentlicht. Öffne die Adresse im Tor Browser –
            dann verlässt dein Zugriff das Tor-Netz nicht.
          </p>
        </div>
      </div>

      {host ? (
        <div className="access-onion">
          <code className="onion-host">{host}</code>
          <CopyButton text={host} label="Onion-Adresse kopieren" />
        </div>
      ) : (
        <p className="onion-pending">Die Onion-Adresse des Panels wird nach dem Tor-Start erzeugt …</p>
      )}

      <div className="access-meta">
        <span className="meta-pill">
          <Icon name="onion" size={16} /> {data.tor?.onions_ready ?? 0}/{data.tor?.onions_total ?? 0} Onions aktiv
        </span>
        {!viaTor && panel.lan_url ? (
          <span className="meta-pill meta-muted">LAN: {panel.lan_url}</span>
        ) : (
          <span className="meta-pill meta-ok">Du bist über Tor verbunden</span>
        )}
        <span className={`meta-pill ${data.snowflake?.enabled ? 'meta-ok' : 'meta-muted'}`}>
          <Icon name="snowflake" size={16} /> Snowflake-Proxy {data.snowflake?.enabled ? 'aktiv' : 'aus'}
        </span>
      </div>
    </section>
  );
}

function FirstSteps() {
  return (
    <section className="card steps-card" aria-labelledby="steps-title">
      <h2 id="steps-title">So nutzt du OnionHafen</h2>
      <ol className="steps">
        <li>
          <span className="step-num">1</span>
          <div>
            <strong>Tor Browser starten</strong>
            <span>
              Von <a href="https://www.torproject.org/download/" target="_blank" rel="noopener noreferrer">torproject.org</a>{' '}
              laden oder das vorhandene Tor-Browser-Profil öffnen.
            </span>
          </div>
        </li>
        <li>
          <span className="step-num">2</span>
          <div>
            <strong>Onion-Adresse anklicken</strong>
            <span>
              Jeder Dienst hat eine eigene .onion-Adresse. Der Verkehr bleibt im Tor-Netz, dein Anschluss bleibt unsichtbar.
            </span>
          </div>
        </li>
        <li>
          <span className="step-num">3</span>
          <div>
            <strong>Anmelden &amp; nutzen</strong>
            <span>
              Zugangsdaten für Linkding und FreshRSS stehen in <code>/root/onionhafen-credentials.txt</code> im Container
              (und in der Installations-Zusammenfassung). Vaultwarden: ersten Account im Web-Vault anlegen.
            </span>
          </div>
        </li>
      </ol>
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
              <p>Privatsphäre-Dienste · ein LXC · ein Tor</p>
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
                  <ServiceCard key={service.id} service={service} />
                ))}
              </div>
            </section>

            <FirstSteps />

            <footer className="footer">
              <p>
                OnionHafen v{data.version} · keine externen Skripte, Fonts oder Tracker ·{' '}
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
