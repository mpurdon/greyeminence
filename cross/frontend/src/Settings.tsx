import { useEffect, useState } from "react";
import { api, type AutoRecord, type Settings as S } from "./lib/api";

const MODES: { value: AutoRecord; label: string; help: string }[] = [
  {
    value: "auto",
    label: "Record calls automatically",
    help: "Teams, Zoom, Webex and Slack calls start recording on their own and stop when the call ends. Browsers and Discord ask first.",
  },
  { value: "ask", label: "Ask me each time", help: "A notification asks whether to record when a call app takes the mic." },
  { value: "off", label: "Off", help: "Only record when you press Start." },
];

export function Settings() {
  const [s, setS] = useState<S | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [event, setEvent] = useState<string | null>(null);

  useEffect(() => {
    let alive = true;
    const tick = async () => {
      try {
        const d = await api.settings();
        if (alive) setS(d);
      } catch (e) {
        if (alive) setError((e as Error).message);
      }
    };
    tick();
    const t = window.setInterval(tick, 2000);
    return () => {
      alive = false;
      clearInterval(t);
    };
  }, []);

  if (!s) return <div className="muted">{error ?? "Loading…"}</div>;
  const g = s.graph;

  const run = async (fn: () => Promise<unknown>) => {
    setError(null);
    try {
      await fn();
      setS(await api.settings());
    } catch (e) {
      setError((e as Error).message);
    }
  };

  return (
    <div className="narrow">
      <h2>Settings</h2>

      <section className="panel col gap">
        <h3>Calls</h3>
        {MODES.map((m) => (
          <label key={m.value} className="radio">
            <input
              type="radio"
              className="check"
              name="auto_record"
              checked={s.auto_record === m.value}
              onChange={() => run(() => api.saveSettings(m.value))}
            />
            <span>
              <strong>{m.label}</strong>
              <br />
              <span className="muted small">{m.help}</span>
            </span>
          </label>
        ))}
        <div className="small">
          {s.watcher.error ? (
            <span className="error">Call detection isn't working: {s.watcher.error}</span>
          ) : s.watcher.calls.length ? (
            <>
              <span className="dot live" /> Call in progress:{" "}
              {s.watcher.calls.map((c) => `${c.label}${c.mic ? ` (mic: ${c.mic})` : ""}`).join(", ")}
            </>
          ) : (
            <span className="muted">No call app is using the mic right now.</span>
          )}
        </div>
      </section>

      <section className="panel col gap">
        <h3>Microsoft 365 calendar</h3>
        <p className="muted small" style={{ margin: 0 }}>
          With this on, a recording is named after the calendar event you're in. The invitees' names go to the
          summary, so action items say who instead of "Them".
        </p>
        {!g.configured && (
          <div className="small">
            Not set up. Register an app in Entra and put its client ID in <code>backend/.env</code> as{" "}
            <code>GRAPH_CLIENT_ID</code> (steps in <code>cross/README.md</code>), then restart.
          </div>
        )}
        {g.configured && g.signed_in && (
          <>
            <div>
              Signed in as <strong>{g.account}</strong>
            </div>
            <div className="row">
              <button
                className="secondary"
                onClick={() =>
                  run(async () => {
                    const r = await api.graphNow();
                    setEvent(r.event ? `${r.event.subject} — ${r.event.attendees.length} invitees` : "No meeting on your calendar right now.");
                  })
                }
              >
                What am I in right now?
              </button>
              <button className="secondary danger-text" onClick={() => run(api.graphLogout)}>
                Sign out
              </button>
            </div>
            {event && <div className="small">{event}</div>}
          </>
        )}
        {g.configured && !g.signed_in && !g.pending && (
          <div className="row">
            <a className="button" href="/api/graph/login/browser">
              Sign in to Microsoft 365
            </a>
            <button className="secondary" onClick={() => run(api.graphLogin)} title="For when the browser sign-in is blocked">
              Use a code instead
            </button>
          </div>
        )}
        {g.pending && (
          <div className="col gap">
            <div>
              Go to{" "}
              <a href={g.pending.verification_uri} target="_blank" rel="noreferrer">
                {g.pending.verification_uri}
              </a>{" "}
              and enter this code:
            </div>
            <div className="code">{g.pending.user_code}</div>
            <div className="muted small">This page updates by itself when you've finished.</div>
          </div>
        )}
        {g.error && <div className="error small">{g.error}</div>}
      </section>
      {error && <div className="error">{error}</div>}
    </div>
  );
}
