import { useEffect, useLayoutEffect, useRef, useState } from "react";
import { api, fmtTime, type Meeting, type Segment } from "./lib/api";

const BUSY = new Set(["recording", "transcribing", "summarizing"]);

interface Turn {
  speaker: string;
  start: number;
  text: string;
}

function toTurns(segs: Segment[]): Turn[] {
  // One paragraph per stretch of speech: same speaker, no long pause, under a minute.
  const out: (Turn & { end: number })[] = [];
  for (const s of segs) {
    const last = out[out.length - 1];
    if (last && last.speaker === s.speaker && s.start - last.end < 3 && s.start - last.start < 60) {
      last.text += " " + s.text;
      last.end = s.end;
    } else out.push({ speaker: s.speaker, start: s.start, end: s.end, text: s.text });
  }
  return out;
}

function speakerClass(sp: string) {
  if (sp === "Me") return "sp-me";
  if (sp === "Them") return "sp-them";
  return "sp-other";
}

function Meter({ label, level, error }: { label: string; level: number; error: string | null }) {
  // RMS 0.001 (-60 dB) .. 0.3 (-10 dB) mapped onto the bar.
  const db = 20 * Math.log10(Math.max(level, 1e-4));
  const pct = Math.min(100, Math.max(0, ((db + 60) / 50) * 100));
  return (
    <div className="meter">
      <span className="small">{label}</span>
      <div className="bar">
        <div style={{ width: `${pct}%` }} />
      </div>
      {error && <span className="error small">{error}</span>}
    </div>
  );
}

export function MeetingView({ id, onChanged, onDeleted }: { id: number; onChanged: () => void; onDeleted: () => void }) {
  const [m, setM] = useState<Meeting | null>(null);
  const [error, setError] = useState<string | null>(null);
  const [editing, setEditing] = useState(false);
  const [title, setTitle] = useState("");
  const [question, setQuestion] = useState("");
  const [answer, setAnswer] = useState<string | null>(null);
  const [asking, setAsking] = useState(false);
  const scroller = useRef<HTMLDivElement>(null);
  const stick = useRef(true);
  const lastStatus = useRef<string | null>(null);

  useEffect(() => {
    let alive = true;
    let timer: number | undefined;
    const tick = async () => {
      try {
        const d = await api.meeting(id);
        if (!alive) return;
        setM(d);
        if (lastStatus.current !== d.status) {
          lastStatus.current = d.status;
          onChanged();
        }
        timer = window.setTimeout(tick, BUSY.has(d.status) ? (d.status === "recording" ? 500 : 1500) : 10000);
      } catch (e) {
        if (alive) setError((e as Error).message);
      }
    };
    tick();
    return () => {
      alive = false;
      clearTimeout(timer);
    };
  }, [id, onChanged]);

  useLayoutEffect(() => {
    const el = scroller.current;
    if (el && stick.current) el.scrollTop = el.scrollHeight;
  }, [m?.segments.length]);

  if (!m) return <div className="muted">{error ?? "Loading…"}</div>;

  const act = async (fn: () => Promise<unknown>) => {
    setError(null);
    try {
      await fn();
      setM(await api.meeting(id));
      onChanged();
    } catch (e) {
      setError((e as Error).message);
    }
  };

  const onAsk = async () => {
    if (!question.trim()) return;
    setAsking(true);
    setAnswer(null);
    try {
      setAnswer((await api.ask(id, question)).answer);
    } catch (e) {
      setAnswer(`Error: ${(e as Error).message}`);
    } finally {
      setAsking(false);
    }
  };

  const turns = toTurns(m.segments);
  const s = m.summary;

  return (
    <div className="meeting">
      <header className="meeting-head">
        {editing ? (
          <form
            className="row grow"
            onSubmit={(e) => {
              e.preventDefault();
              setEditing(false);
              act(() => api.rename(id, title));
            }}
          >
            <input autoFocus value={title} onChange={(e) => setTitle(e.target.value)} />
            <button type="submit">Save</button>
          </form>
        ) : (
          <h2
            className="grow editable"
            title="Click to rename"
            onClick={() => {
              setTitle(m.title);
              setEditing(true);
            }}
          >
            {m.title || "Untitled"}
          </h2>
        )}
        <span className={`badge ${m.status}`}>
          {m.status === "recording" && <span className="dot live" />} {m.status}
          {m.status === "transcribing" && m.backlog > 0 && ` (${m.backlog} chunks left)`}
        </span>
      </header>

      <div className="row muted small">
        {new Date(m.started_at).toLocaleString()}
        {" · "}
        {m.live ? fmtTime(m.live.elapsed_s) : fmtTime(m.duration_s)}
        {m.source === "import" && " · imported"}
        {m.app && ` · ${m.app}${m.auto ? " (recorded automatically)" : ""}`}
        {m.live?.app_streams === 0 && ` · waiting for ${m.app} audio…`}
      </div>
      {m.attendees.length > 0 && (
        <div className="topics" title="Invited, from your calendar">
          {m.attendees.map((a) => (
            <span key={a.email || a.name} className="chip">
              {a.name}
            </span>
          ))}
        </div>
      )}

      <div className="row toolbar">
        {m.status === "recording" && (
          <button className="danger" onClick={() => act(() => api.stop(id))}>
            ■ Stop
          </button>
        )}
        {!BUSY.has(m.status) && m.segments.length > 0 && (
          <button className="secondary" onClick={() => act(() => api.summarize(id))}>
            {s ? "Regenerate summary" : "Summarize"}
          </button>
        )}
        <a className="button secondary" href={`/api/meetings/${id}/export.md`} download={`${m.title || "meeting"}.md`}>
          Export markdown
        </a>
        {!BUSY.has(m.status) && (
          <button
            className="secondary danger-text"
            onClick={() => {
              if (confirm(`Delete "${m.title}" and its audio?`))
                api.remove(id).then(onDeleted, (e) => setError((e as Error).message));
            }}
          >
            Delete
          </button>
        )}
      </div>

      {m.live && (
        <div className="panel meters">
          {m.live.channels.map((c) => (
            <Meter key={c.channel} label={c.channel === "mic" ? "Mic" : m.app ? `${m.app} audio` : "Computer audio"} level={c.level} error={c.error} />
          ))}
          {m.backlog > 1 && <span className="muted small">transcribing… {m.backlog} chunks queued</span>}
        </div>
      )}
      {(error || m.error) && <div className="error">{error ?? m.error}</div>}

      <div className="columns">
        <section className="panel transcript">
          <h3>Transcript</h3>
          <div
            className="scroll"
            ref={scroller}
            onScroll={(e) => {
              const el = e.currentTarget;
              stick.current = el.scrollHeight - el.scrollTop - el.clientHeight < 60;
            }}
          >
            {turns.length === 0 && (
              <div className="muted">
                {m.status === "recording" ? "Listening… text appears after each pause in speech." : "No speech."}
              </div>
            )}
            {turns.map((t, i) => (
              <p key={i} className="turn">
                <span className="ts">{fmtTime(t.start)}</span>
                <span className={`speaker ${speakerClass(t.speaker)}`}>{t.speaker}</span>
                <span>{t.text}</span>
              </p>
            ))}
          </div>
        </section>

        <section className="panel insights">
          <h3>Summary</h3>
          {m.status === "summarizing" && <div className="muted">Summarizing with the local LLM…</div>}
          {!s && m.status !== "summarizing" && <div className="muted">No summary yet.</div>}
          {s && (
            <>
              {s.summary.map((sec, i) => (
                <div key={i} className="section">
                  <h4>{sec.title}</h4>
                  {sec.intro && <p className="muted">{sec.intro}</p>}
                  <ul>
                    {sec.points.map((p, j) => (
                      <li key={j}>
                        <strong>{p.label}:</strong> {p.detail}
                      </li>
                    ))}
                  </ul>
                </div>
              ))}
              {s.decisions.length > 0 && (
                <div className="section">
                  <h4>Decisions</h4>
                  <ul>
                    {s.decisions.map((d, i) => (
                      <li key={i}>{d}</li>
                    ))}
                  </ul>
                </div>
              )}
              {s.action_items.length > 0 && (
                <div className="section">
                  <h4>Action items</h4>
                  <ul className="actions">
                    {s.action_items.map((a, i) => (
                      <li key={i} title={a.source_quote ? `"${a.source_quote}"` : undefined}>
                        ☐ {a.text}
                        {a.assignee && <span className="muted"> ({a.assignee})</span>}
                      </li>
                    ))}
                  </ul>
                </div>
              )}
              {s.follow_ups.length > 0 && (
                <div className="section">
                  <h4>Worth following up</h4>
                  <ul>
                    {s.follow_ups.map((q, i) => (
                      <li key={i}>{q}</li>
                    ))}
                  </ul>
                </div>
              )}
              {s.topics.length > 0 && (
                <div className="topics">
                  {s.topics.map((t) => (
                    <span key={t} className="chip">
                      {t}
                    </span>
                  ))}
                </div>
              )}
            </>
          )}

          <h3>Ask about this meeting</h3>
          <form
            className="row"
            onSubmit={(e) => {
              e.preventDefault();
              onAsk();
            }}
          >
            <input
              className="grow"
              value={question}
              onChange={(e) => setQuestion(e.target.value)}
              placeholder="What did we agree about the deadline?"
            />
            <button type="submit" disabled={asking || m.segments.length === 0}>
              {asking ? "Thinking…" : "Ask"}
            </button>
          </form>
          {answer && <div className="answer">{answer}</div>}
        </section>
      </div>
    </div>
  );
}
