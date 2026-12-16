"""Meeting lifecycle: capture -> chunk -> transcribe (one GPU worker) -> summarize."""

from __future__ import annotations

import json
import logging
import queue
import re
import shutil
import subprocess
import threading
import time
from dataclasses import dataclass
from datetime import datetime
from difflib import SequenceMatcher
from pathlib import Path

import numpy as np
from sqlmodel import select

from .calls import AppAudioTap, AppProfile, cleanup_stale_taps
from .capture import Segmenter, SourceCapture
from .config import settings
from .db import Meeting, Segment, session, utcnow
from .notify import notify, open_url
from .transcribe import SAMPLE_RATE, transcribe_array, wake_gpu_retry

log = logging.getLogger("greyeminence")


def meeting_dir(meeting_id: int) -> Path:
    d = settings.path(settings.data_dir) / "meetings" / str(meeting_id)
    d.mkdir(parents=True, exist_ok=True)
    return d


# --- echo dedupe ---------------------------------------------------------------
# On speakers (not a headset) the mic also hears the other side of the call, so
# their words would show up twice: once as "Them" and again as "Me".

_WORD = re.compile(r"[a-z0-9']+")


def _words(t: str) -> str:
    return " ".join(_WORD.findall(t.lower()))


def is_echo(mic_text: str, sys_text: str) -> bool:
    a, b = _words(mic_text), _words(sys_text)
    if len(a) < 8 or not b:
        return False
    m = SequenceMatcher(None, a, b, autojunk=False)
    matched = sum(blk.size for blk in m.get_matching_blocks())
    return matched / min(len(a), len(b)) >= 0.7


def _overlapping(s, meeting_id: int, channel: str, start: float, end: float) -> list[Segment]:
    return list(
        s.exec(
            select(Segment).where(
                Segment.meeting_id == meeting_id,
                Segment.channel == channel,
                Segment.start <= end + 2.0,
                Segment.end >= start - 2.0,
            )
        )
    )


# --- the GPU worker ------------------------------------------------------------


@dataclass
class Job:
    meeting_id: int
    channel: str
    speaker: str
    offset: float
    audio: np.ndarray


@dataclass
class Finalize:
    meeting_id: int


class Worker:
    """Single thread that owns Whisper, so chunks from both channels queue up."""

    def __init__(self) -> None:
        self.q: queue.Queue[Job | Finalize | None] = queue.Queue()
        self.thread = threading.Thread(target=self._run, name="whisper", daemon=True)

    def start(self) -> None:
        self.thread.start()

    def backlog(self, meeting_id: int) -> int:
        with self.q.mutex:
            return sum(1 for j in self.q.queue if isinstance(j, Job) and j.meeting_id == meeting_id)

    def _run(self) -> None:
        while True:
            job = self.q.get()
            if job is None:
                return
            try:
                if isinstance(job, Job):
                    self._transcribe(job)
                else:
                    _finalize(job.meeting_id)
            except Exception as e:
                log.exception("worker job failed")
                if isinstance(job, Finalize):
                    _set(job.meeting_id, status="error", error=str(e))
            finally:
                self.q.task_done()  # shutdown waits on unfinished_tasks

    def _transcribe(self, job: Job) -> None:
        pieces = transcribe_array(job.audio)
        if not pieces:
            return
        with session() as s:
            for p in pieces:
                seg = Segment(
                    meeting_id=job.meeting_id,
                    channel=job.channel,
                    speaker=job.speaker,
                    start=round(job.offset + p.start, 2),
                    end=round(job.offset + p.end, 2),
                    text=p.text,
                )
                if settings.echo_dedupe and job.channel == "mic":
                    near = _overlapping(s, job.meeting_id, "system", seg.start, seg.end)
                    if any(is_echo(seg.text, o.text) for o in near):
                        continue
                if settings.echo_dedupe and job.channel == "system":
                    for o in _overlapping(s, job.meeting_id, "mic", seg.start, seg.end):
                        if is_echo(o.text, seg.text):
                            s.delete(o)
                s.add(seg)
            s.commit()


worker = Worker()


def _set(meeting_id: int, **fields) -> None:
    with session() as s:
        m = s.get(Meeting, meeting_id)
        if not m:
            return
        for k, v in fields.items():
            setattr(m, k, v)
        s.add(m)
        s.commit()


def _finalize(meeting_id: int) -> None:
    """Runs on the worker once every chunk of the meeting has been transcribed."""
    _compress_audio(meeting_id)
    with session() as s:
        has_text = s.exec(select(Segment.id).where(Segment.meeting_id == meeting_id).limit(1)).first()
    if settings.summarize_on_stop and has_text:
        _set(meeting_id, status="summarizing")
        threading.Thread(target=summarize_meeting, args=(meeting_id,), daemon=True).start()
    else:
        _set(meeting_id, status="done")


def summarize_meeting(meeting_id: int) -> None:
    from .summarize import summarize  # late import: keeps LLM code off the capture path

    try:
        summary = summarize(meeting_id)
        fields = {"status": "done", "summary_json": summary.json, "error": None}
        with session() as s:
            m = s.get(Meeting, meeting_id)
            if m and summary.title and (m.title_source or "placeholder") == "placeholder":
                fields["title"] = summary.title
                fields["title_source"] = "summary"
        _set(meeting_id, **fields)
        _notify_done(meeting_id, None)
    except Exception as e:
        log.exception("summary failed")
        _set(meeting_id, status="done", error=f"Summary failed: {e}")
        _notify_done(meeting_id, str(e))


def _notify_done(meeting_id: int, error: str | None) -> None:
    with session() as s:
        m = s.get(Meeting, meeting_id)
    if not m or not m.auto:  # you were looking at the app for manual ones
        return
    notify(
        f"Summary ready: {m.title}" if not error else f"Saved: {m.title}",
        "" if not error else f"The summary failed: {error[:120]}",
        actions={"open": "Open"},
        on_action=lambda _k: open_url(f"{settings.public_url}/?meeting={meeting_id}"),
        icon="document-edit",
    )


def _compress_audio(meeting_id: int) -> None:
    """16 kHz WAV is ~115 MB/hour per channel; Opus is ~1/30 of that."""
    d = meeting_dir(meeting_id)
    for wav in d.glob("*.wav"):
        if not settings.keep_audio:
            wav.unlink(missing_ok=True)
            continue
        if not shutil.which("ffmpeg"):
            continue
        out = wav.with_suffix(".opus")
        r = subprocess.run(
            ["ffmpeg", "-y", "-loglevel", "error", "-i", str(wav), "-c:a", "libopus", "-b:a", "24k", str(out)],
            capture_output=True,
        )
        if r.returncode == 0 and out.stat().st_size > 0:
            wav.unlink(missing_ok=True)


# --- live meetings -------------------------------------------------------------


class LiveMeeting:
    def __init__(
        self,
        meeting_id: int,
        mic: str,
        system: str | None,
        tap: AppAudioTap | None = None,
        auto: bool = False,
        app: str | None = None,
    ):
        self.id = meeting_id
        self.t0 = time.monotonic()
        self.tap = tap
        self.auto = auto
        self.app = app
        self._stop = threading.Event()
        if tap:
            system = tap.device
        d = meeting_dir(meeting_id)
        self.captures: list[tuple[SourceCapture, Segmenter]] = []
        # Without the computer-audio channel this is a room recording: the mic
        # hears everyone, so it can't claim the words are all "Me".
        chans = [("mic", settings.me_label if system else "Speaker", mic)]
        if system:
            chans.append(("system", settings.them_label, system))
        for channel, speaker, device in chans:
            seg = Segmenter(self._emitter(channel, speaker))
            cap = SourceCapture(device, channel, seg.push, d / f"{channel}.wav")
            self.captures.append((cap, seg))

    def _emitter(self, channel: str, speaker: str):
        def emit(offset: float, audio: np.ndarray) -> None:
            worker.q.put(Job(self.id, channel, speaker, offset, audio))

        return emit

    def start(self) -> None:
        started: list[SourceCapture] = []
        try:
            if self.tap:
                self.tap.refresh()
            for cap, _ in self.captures:
                cap.start()
                started.append(cap)
        except Exception:
            for cap in started:
                cap.stop()
            raise
        if self.tap:
            threading.Thread(target=self._keep_tapped, name="tap", daemon=True).start()

    def _keep_tapped(self) -> None:
        """Call apps open new playback streams mid-call (device switch, screen share)."""
        while not self._stop.wait(0.5):
            try:
                self.tap.refresh()
            except Exception:
                log.exception("tap refresh failed")

    def stop(self) -> None:
        self._stop.set()
        for cap, seg in self.captures:
            cap.stop()
            seg.flush()
        if self.tap:
            self.tap.close()

    def status(self) -> dict:
        return {
            "elapsed_s": round(time.monotonic() - self.t0, 1),
            "app": self.app,
            "auto": self.auto,
            "app_streams": self.tap.linked_streams if self.tap else None,
            "channels": [
                {"channel": c.label, "device": c.device, "level": round(c.level, 4), "error": c.error}
                for c, _ in self.captures
            ],
        }


class Manager:
    def __init__(self) -> None:
        self.live: LiveMeeting | None = None
        self.lock = threading.Lock()

    def start(
        self,
        title: str,
        mic: str | None,
        system: str | None,
        capture_system: bool,
        *,
        profile: AppProfile | None = None,
        auto: bool = False,
    ) -> int:
        """Start recording. With `profile`, "Them" is that app's audio only."""
        with self.lock:
            if self.live:
                raise RuntimeError("A meeting is already recording")
            wake_gpu_retry()
            title = title.strip()
            app = profile.name if profile else None
            with session() as s:
                m = Meeting(
                    title=title or f"{app + ' call' if app else 'Meeting'} · {datetime.now():%a %b %d, %H:%M}",
                    title_source="user" if title else "placeholder",
                    status="recording",
                    app=app,
                    auto=auto,
                )
                s.add(m)
                s.commit()
                s.refresh(m)
                mid = m.id
            tap = None
            if profile and capture_system:
                tap = AppAudioTap(profile, mid)
                try:
                    tap.open()
                except Exception:
                    log.exception("could not create the app tap; recording all computer audio instead")
                    tap = None
            try:
                live = LiveMeeting(
                    mid,
                    mic or settings.mic_source,
                    (system or settings.system_source) if capture_system else None,
                    tap=tap,
                    auto=auto,
                    app=app,
                )
                live.start()
            except Exception as e:
                if tap:
                    tap.close()
                _set(mid, status="error", error=str(e), ended_at=utcnow())
                raise
            self.live = live
        threading.Thread(target=_attach_calendar, args=(mid,), daemon=True).start()
        return mid

    def stop(self, meeting_id: int) -> None:
        with self.lock:
            live = self.live
            if not live or live.id != meeting_id:
                raise LookupError("That meeting is not recording")
            elapsed = time.monotonic() - live.t0
            # Release the sources before another meeting can start on them.
            live.stop()
            self.live = None
        _set(meeting_id, status="transcribing", ended_at=utcnow(), duration_s=round(elapsed, 1))
        worker.q.put(Finalize(meeting_id))

    def live_status(self, meeting_id: int) -> dict | None:
        live = self.live
        return live.status() if live and live.id == meeting_id else None

    def import_file(self, path: Path, title: str, user_title: bool = False) -> int:
        with session() as s:
            m = Meeting(
                title=title,
                title_source="user" if user_title else "placeholder",
                source="import",
                status="transcribing",
                ended_at=utcnow(),
            )
            s.add(m)
            s.commit()
            s.refresh(m)
            mid = m.id
        dest = meeting_dir(mid) / f"import{path.suffix}"
        shutil.move(str(path), dest)
        threading.Thread(target=self._decode_and_queue, args=(mid, dest), daemon=True).start()
        return mid

    def _decode_and_queue(self, mid: int, path: Path) -> None:
        try:
            r = subprocess.run(
                ["ffmpeg", "-loglevel", "error", "-i", str(path), "-ac", "1", "-ar", str(SAMPLE_RATE), "-f", "f32le", "-"],
                capture_output=True,
                check=True,
            )
        except subprocess.CalledProcessError as e:
            _set(mid, status="error", error=f"ffmpeg could not decode the file: {e.stderr.decode(errors='replace')[-500:]}")
            return
        audio = np.frombuffer(r.stdout, dtype=np.float32)
        _set(mid, duration_s=round(len(audio) / SAMPLE_RATE, 1))
        seg = Segmenter(lambda off, a: worker.q.put(Job(mid, "file", "Speaker", off, a)))
        step = SAMPLE_RATE * 10
        for i in range(0, len(audio), step):
            seg.push(audio[i : i + step])
        seg.flush()
        worker.q.put(Finalize(mid))

    def shutdown(self) -> None:
        if self.live:
            self.stop(self.live.id)


manager = Manager()


def _attach_calendar(meeting_id: int) -> None:
    """Name the meeting after the calendar event you're in, and note who's invited."""
    from . import graph

    if not graph.configured():
        return
    try:
        ev = graph.current_event()
    except Exception:
        log.exception("calendar lookup failed")
        return
    if not ev:
        return
    with session() as s:
        m = s.get(Meeting, meeting_id)
        if not m:
            return
        m.attendees_json = json.dumps(ev["attendees"])
        if ev["subject"] and m.title_source in ("placeholder", "summary", None):
            m.title = ev["subject"]
            m.title_source = "calendar"
        s.add(m)
        s.commit()


def recover_interrupted() -> None:
    """Meetings that were mid-flight when the backend stopped (logout, crash, restart).

    What was transcribed is kept; any that got that far are summarized now.
    """
    cleanup_stale_taps()
    redo: list[int] = []
    with session() as s:
        for m in s.exec(select(Meeting).where(Meeting.status.in_(["recording", "transcribing", "summarizing"]))):
            has_text = s.exec(select(Segment.id).where(Segment.meeting_id == m.id).limit(1)).first()
            m.error = "Interrupted: the app stopped before this meeting finished. The transcript may be incomplete."
            m.ended_at = m.ended_at or utcnow()
            m.status = "summarizing" if has_text and settings.summarize_on_stop else "error"
            if m.status == "summarizing":
                redo.append(m.id)
            s.add(m)
        s.commit()
    for mid in redo:
        _compress_audio(mid)
        threading.Thread(target=_resummarize_interrupted, args=(mid,), daemon=True).start()


def _resummarize_interrupted(meeting_id: int) -> None:
    summarize_meeting(meeting_id)
    with session() as s:
        m = s.get(Meeting, meeting_id)
        failed = bool(m and m.error)
    if not failed:  # keep a summary-failure message rather than hiding it
        _set(meeting_id, error="Interrupted: the app stopped before this meeting finished. The transcript may be incomplete.")
