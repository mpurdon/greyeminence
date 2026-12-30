import { useEffect, useState } from "react";
import { api, type AudioSource, type Settings } from "./lib/api";

const DEFAULT = "";

export function NewMeeting({ onStarted }: { onStarted: (id: number) => void }) {
  const [title, setTitle] = useState("");
  const [sources, setSources] = useState<AudioSource[]>([]);
  const [defaults, setDefaults] = useState<{ source: string | null; sink: string | null }>({ source: null, sink: null });
  const [mic, setMic] = useState(localStorage.getItem("ge.mic") ?? DEFAULT);
  const [sys, setSys] = useState(localStorage.getItem("ge.sys") ?? DEFAULT);
  const [captureSystem, setCaptureSystem] = useState(localStorage.getItem("ge.captureSystem") !== "false");
  const [busy, setBusy] = useState(false);
  const [calls, setCalls] = useState<Settings["watcher"]["calls"]>([]);
  const [appOnly, setAppOnly] = useState(true);
  const [error, setError] = useState<string | null>(null);

  const load = () =>
    api
      .sources()
      .then((r) => {
        setSources(r.sources);
        setDefaults(r.defaults);
      })
      .catch((e) => setError(`Could not list audio devices: ${e.message}`));

  useEffect(() => {
    load();
    const poll = () => api.settings().then((s) => setCalls(s.watcher.calls), () => {});
    poll();
    const t = window.setInterval(poll, 2000);
    return () => clearInterval(t);
  }, []);
  const call = calls[0];

  const inputs = sources.filter((s) => !s.is_monitor);
  const monitors = sources.filter((s) => s.is_monitor);
  const nameOf = (n: string | null) => sources.find((s) => s.name === n)?.description ?? n ?? "unknown";

  const start = async () => {
    setBusy(true);
    setError(null);
    localStorage.setItem("ge.mic", mic);
    localStorage.setItem("ge.sys", sys);
    localStorage.setItem("ge.captureSystem", String(captureSystem));
    try {
      const { id } = await api.start({
        title,
        mic_source: mic || null,
        system_source: sys || null,
        capture_system: captureSystem,
        app: call && appOnly && captureSystem ? call.app : null,
      });
      onStarted(id);
    } catch (e) {
      setError((e as Error).message);
    } finally {
      setBusy(false);
    }
  };

  return (
    <div className="narrow">
      <h2>New meeting</h2>
      <div className="panel col gap">
        <label className="col">
          <span className="label">Title (optional — the summary will name it otherwise)</span>
          <input value={title} onChange={(e) => setTitle(e.target.value)} placeholder="Weekly sync" />
        </label>
        <label className="col">
          <span className="label">Your microphone → "Me"</span>
          <select value={mic} onChange={(e) => setMic(e.target.value)}>
            <option value={DEFAULT}>System default ({nameOf(defaults.source)})</option>
            {inputs.map((s) => (
              <option key={s.name} value={s.name}>
                {s.description}
              </option>
            ))}
          </select>
        </label>
        <label className="row">
          <input
            type="checkbox"
            className="check"
            checked={captureSystem}
            onChange={(e) => setCaptureSystem(e.target.checked)}
          />
          <span>Capture computer audio (the other people on a Zoom/Meet/Teams call) → "Them"</span>
        </label>
        {captureSystem && call && (
          <label className="row">
            <input type="checkbox" className="check" checked={appOnly} onChange={(e) => setAppOnly(e.target.checked)} />
            <span>
              <span className="dot live" /> {call.label} is in a call: record only its audio (no notification sounds or
              music)
            </span>
          </label>
        )}
        {captureSystem && !(call && appOnly) && (
          <label className="col">
            <span className="label">Computer audio from</span>
            <select value={sys} onChange={(e) => setSys(e.target.value)}>
              <option value={DEFAULT}>Whatever is the default output ({nameOf(defaults.sink ? `${defaults.sink}.monitor` : null)})</option>
              {monitors.map((s) => (
                <option key={s.name} value={s.name}>
                  {s.description}
                </option>
              ))}
            </select>
          </label>
        )}
        <div className="row">
          <button onClick={start} disabled={busy}>
            {busy ? "Starting…" : "● Start recording"}
          </button>
          <button className="secondary" onClick={load}>
            Refresh devices
          </button>
        </div>
        {error && <div className="error">{error}</div>}
      </div>
      <p className="muted small">
        Wear headphones on calls if you can. With speakers, the mic also hears the other side; Grey Eminence
        drops those echoed lines, but a headset gives cleaner "Me" vs "Them" labels. For an in-person meeting,
        untick computer audio. The mic then hears everyone, so its lines are labeled "Speaker".
      </p>
    </div>
  );
}
