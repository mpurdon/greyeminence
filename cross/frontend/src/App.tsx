import { useCallback, useEffect, useRef, useState } from "react";
import { api, fmtTime, type MeetingRow } from "./lib/api";
import { NewMeeting } from "./NewMeeting";
import { MeetingView } from "./MeetingView";
import { Settings } from "./Settings";

type View = number | "new" | "settings";

function initialView(): View {
  // Notifications open /?meeting=<id>
  const q = new URLSearchParams(location.search);
  if (q.get("view") === "settings") return "settings"; // back from Microsoft sign-in
  const id = Number(q.get("meeting"));
  return id > 0 ? id : "new";
}

export function App() {
  const [meetings, setMeetings] = useState<MeetingRow[]>([]);
  const [selected, setSelected] = useState<View>(initialView);
  const [status, setStatus] = useState<string>("connecting…");
  const [error, setError] = useState<string | null>(null);
  const fileRef = useRef<HTMLInputElement>(null);

  const refresh = useCallback(async () => {
    try {
      const rows = await api.meetings();
      setMeetings(rows);
      // A call just started recording by itself: show it instead of the start form.
      const rec = rows.find((m) => m.status === "recording");
      if (rec) setSelected((v) => (v === "new" ? rec.id : v));
    } catch (e) {
      setError((e as Error).message);
    }
  }, []);

  useEffect(() => {
    api
      .health()
      .then((h) => {
        setStatus(`${h.whisper} · ${h.llm}`);
        if (h.recording_meeting_id) setSelected((v) => (v === "new" ? h.recording_meeting_id! : v));
      })
      .catch(() => setStatus("Backend unreachable — is it running on :8000?"));
    refresh();
    // Calls start recording by themselves, so keep the list fresh.
    const t = window.setInterval(refresh, 4000);
    return () => clearInterval(t);
  }, [refresh]);

  useEffect(() => {
    const url = typeof selected === "number" ? `/?meeting=${selected}` : "/";
    if (location.pathname + location.search !== url) history.replaceState(null, "", url);
  }, [selected]);

  const onImport = async (f: File | undefined) => {
    if (!f) return;
    setError(null);
    try {
      const { id } = await api.importFile(f);
      await refresh();
      setSelected(id);
    } catch (e) {
      setError(`Import failed: ${(e as Error).message}`);
    } finally {
      if (fileRef.current) fileRef.current.value = "";
    }
  };

  const recording = meetings.find((m) => m.status === "recording");

  return (
    <div className="layout">
      <aside className="sidebar">
        <h1>Grey Eminence</h1>
        <div className="muted small">{status}</div>
        <div className="col gap">
          <button onClick={() => setSelected("new")} disabled={!!recording}>
            + New meeting
          </button>
          <button className="secondary" onClick={() => fileRef.current?.click()}>
            Import recording…
          </button>
          <input
            ref={fileRef}
            type="file"
            accept="audio/*,video/*"
            hidden
            onChange={(e) => onImport(e.target.files?.[0])}
          />
        </div>
        {error && <div className="error small">{error}</div>}
        <nav className="list">
          {meetings.map((m) => (
            <button
              key={m.id}
              className={`item ${selected === m.id ? "active" : ""}`}
              onClick={() => setSelected(m.id)}
            >
              <div className="item-title">
                {m.status === "recording" && <span className="dot live" />} {m.title || "Untitled"}
              </div>
              {m.app && <span className="tag">{m.app}</span>}
              <div className="muted small">
                {new Date(m.started_at).toLocaleString([], { dateStyle: "medium", timeStyle: "short" })}
                {m.duration_s > 0 && ` · ${fmtTime(m.duration_s)}`}
                {m.status !== "done" && ` · ${m.status}`}
              </div>
            </button>
          ))}
        </nav>
        <button className={`item settings-link ${selected === "settings" ? "active" : ""}`} onClick={() => setSelected("settings")}>
          ⚙ Settings
        </button>
      </aside>
      <main className="main">
        {selected === "settings" ? (
          <Settings />
        ) : selected === "new" ? (
          <NewMeeting
            onStarted={async (id) => {
              await refresh();
              setSelected(id);
            }}
          />
        ) : (
          <MeetingView
            key={selected}
            id={selected}
            onChanged={refresh}
            onDeleted={async () => {
              setSelected("new");
              await refresh();
            }}
          />
        )}
      </main>
    </div>
  );
}
