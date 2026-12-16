export type Status = "recording" | "transcribing" | "summarizing" | "done" | "error";

export interface MeetingRow {
  id: number;
  title: string;
  source: "live" | "import";
  status: Status;
  started_at: string;
  ended_at: string | null;
  duration_s: number;
  error: string | null;
  has_summary: boolean;
  app: string | null;
  auto: boolean;
  title_source: "placeholder" | "summary" | "calendar" | "user";
  attendees: { name: string; email: string }[];
}

export type AutoRecord = "auto" | "ask" | "off";

export interface Settings {
  auto_record: AutoRecord;
  watcher: { mode: AutoRecord; calls: { app: string; label: string; mic: string | null }[]; error: string | null };
  graph: {
    configured: boolean;
    signed_in: boolean;
    account?: string | null;
    error?: string | null;
    pending?: { user_code: string; verification_uri: string; message: string };
  };
}

export interface Segment {
  id: number;
  speaker: string;
  channel: "mic" | "system" | "file";
  start: number;
  end: number;
  text: string;
}

export interface Summary {
  title?: string;
  summary: { title: string; intro?: string; points: { label: string; detail: string }[] }[];
  decisions: string[];
  action_items: { text: string; assignee: string | null; source_quote?: string }[];
  follow_ups: string[];
  topics: string[];
}

export interface LiveStatus {
  elapsed_s: number;
  app: string | null;
  auto: boolean;
  app_streams: number | null;
  channels: { channel: string; device: string; level: number; error: string | null }[];
}

export interface Meeting extends MeetingRow {
  summary: Summary | null;
  segments: Segment[];
  live: LiveStatus | null;
  backlog: number;
}

export interface AudioSource {
  name: string;
  description: string;
  is_monitor: boolean;
  state: string;
}

async function req<T>(path: string, init?: RequestInit): Promise<T> {
  const r = await fetch(`/api${path}`, init);
  if (!r.ok) {
    let msg = `${r.status}`;
    try {
      msg = (await r.json()).detail ?? msg;
    } catch {}
    throw new Error(msg);
  }
  return r.json();
}

const json = (body: unknown): RequestInit => ({
  method: "POST",
  headers: { "content-type": "application/json" },
  body: JSON.stringify(body),
});

export const api = {
  health: () => req<{ ok: boolean; whisper: string; llm: string; recording_meeting_id: number | null }>("/health"),
  sources: () =>
    req<{ sources: AudioSource[]; defaults: { source: string | null; sink: string | null } }>("/audio/sources"),
  meetings: () => req<MeetingRow[]>("/meetings"),
  meeting: (id: number) => req<Meeting>(`/meetings/${id}`),
  start: (body: {
    title: string;
    mic_source: string | null;
    system_source: string | null;
    capture_system: boolean;
    app: string | null;
  }) =>
    req<{ id: number }>("/meetings", json(body)),
  stop: (id: number) => req(`/meetings/${id}/stop`, { method: "POST" }),
  rename: (id: number, title: string) =>
    req(`/meetings/${id}`, { method: "PATCH", headers: { "content-type": "application/json" }, body: JSON.stringify({ title }) }),
  remove: (id: number) => req(`/meetings/${id}`, { method: "DELETE" }),
  summarize: (id: number) => req(`/meetings/${id}/summarize`, { method: "POST" }),
  ask: (id: number, question: string) => req<{ answer: string }>(`/meetings/${id}/ask`, json({ question })),
  settings: () => req<Settings>("/settings"),
  saveSettings: (auto_record: AutoRecord) =>
    req<Settings>("/settings", { method: "PUT", headers: { "content-type": "application/json" }, body: JSON.stringify({ auto_record }) }),
  graphLogin: () => req<Settings["graph"]>("/graph/login", { method: "POST" }),
  graphLogout: () => req<Settings["graph"]>("/graph/logout", { method: "POST" }),
  graphNow: () => req<{ event: { subject: string; attendees: { name: string; email: string }[] } | null }>("/graph/now"),
  importFile: (file: File) => {
    const fd = new FormData();
    fd.append("file", file);
    return req<{ id: number }>("/meetings/import", { method: "POST", body: fd });
  },
};

export function fmtTime(sec: number): string {
  const s = Math.floor(sec);
  const h = Math.floor(s / 3600);
  const m = Math.floor((s % 3600) / 60);
  const ss = String(s % 60).padStart(2, "0");
  return h ? `${h}:${String(m).padStart(2, "0")}:${ss}` : `${String(m).padStart(2, "0")}:${ss}`;
}
