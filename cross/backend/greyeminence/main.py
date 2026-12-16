import html
import json
import logging
import shutil
import tempfile
import threading
import time
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import APIRouter, FastAPI, File, Form, HTTPException, Request, UploadFile
from fastapi.concurrency import run_in_threadpool
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import FileResponse, HTMLResponse, PlainTextResponse, RedirectResponse
from fastapi.staticfiles import StaticFiles
from pydantic import BaseModel
from sqlmodel import delete, select

from . import graph
from . import summarize as summ
from .calls import PROFILES
from .capture import default_devices, list_sources
from .config import BACKEND_DIR, settings
from .db import Meeting, Segment, init_db, iso, session, set_pref
from .pipeline import manager, meeting_dir, recover_interrupted, summarize_meeting, worker, _set
from .transcribe import device as transcribe_device, get_model
from .watcher import mode as auto_record_mode, watcher

logging.basicConfig(level=logging.INFO, format="%(asctime)s %(levelname)s %(name)s: %(message)s")


@asynccontextmanager
async def lifespan(app: FastAPI):
    init_db()
    recover_interrupted()
    get_model()  # load Whisper up front so the first chunk isn't slow
    worker.start()
    watcher.start()
    yield
    watcher.stop()
    manager.shutdown()
    # Give queued transcription a moment to land; anything unfinished is picked
    # up by recover_interrupted() on the next start.
    deadline = time.monotonic() + 45
    while worker.q.unfinished_tasks and time.monotonic() < deadline:
        time.sleep(0.5)


app = FastAPI(lifespan=lifespan, title="Grey Eminence")
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origins,
    allow_methods=["*"],
    allow_headers=["*"],
)
api = APIRouter(prefix="/api")


def _meeting_dict(m: Meeting) -> dict:
    return {
        "id": m.id,
        "title": m.title,
        "source": m.source,
        "status": m.status,
        "started_at": iso(m.started_at),
        "ended_at": iso(m.ended_at),
        "duration_s": m.duration_s,
        "error": m.error,
        "has_summary": bool(m.summary_json),
        "app": m.app,
        "auto": bool(m.auto),
        "title_source": m.title_source,
        "attendees": json.loads(m.attendees_json) if m.attendees_json else [],
    }


def _get(s, meeting_id: int) -> Meeting:
    m = s.get(Meeting, meeting_id)
    if not m:
        raise HTTPException(404, "No such meeting")
    return m


@api.get("/health")
def health() -> dict:
    live = manager.live
    return {
        "ok": True,
        "whisper": f"{settings.whisper_model} ({transcribe_device()})",
        "llm": f"{settings.llm_provider}:{settings.ollama_model if settings.llm_provider == 'ollama' else settings.bedrock_model}",
        "recording_meeting_id": live.id if live else None,
    }


@api.get("/audio/sources")
def audio_sources() -> dict:
    try:
        sources = list_sources()
    except Exception as e:
        raise HTTPException(500, f"pactl failed: {e}")
    return {
        "sources": sources,
        "defaults": default_devices(),
        "configured": {"mic": settings.mic_source, "system": settings.system_source},
    }


class StartRequest(BaseModel):
    title: str = ""
    mic_source: str | None = None
    system_source: str | None = None
    capture_system: bool = True
    # Record only this app's audio as "Them" (a name from /api/settings' calls).
    app: str | None = None


@api.post("/meetings")
def start_meeting(req: StartRequest) -> dict:
    profile = next((p for p in PROFILES if p.name == req.app), None) if req.app else None
    try:
        mid = manager.start(req.title, req.mic_source, req.system_source, req.capture_system, profile=profile)
    except RuntimeError as e:
        raise HTTPException(409 if "already" in str(e) else 500, str(e))
    return {"id": mid}


@api.post("/meetings/{meeting_id}/stop")
def stop_meeting(meeting_id: int) -> dict:
    try:
        manager.stop(meeting_id)
    except LookupError as e:
        raise HTTPException(409, str(e))
    return {"ok": True}


@api.post("/meetings/import")
async def import_meeting(file: UploadFile = File(...), title: str = Form("")) -> dict:
    suffix = Path(file.filename or "audio").suffix or ".bin"
    fd, tmp = tempfile.mkstemp(suffix=suffix)
    with open(fd, "wb") as out:
        await run_in_threadpool(shutil.copyfileobj, file.file, out)
    name = title.strip() or Path(file.filename or "Imported recording").stem
    mid = await run_in_threadpool(manager.import_file, Path(tmp), name, bool(title.strip()))
    return {"id": mid}


@api.get("/meetings")
def list_meetings() -> list[dict]:
    with session() as s:
        rows = s.exec(select(Meeting).order_by(Meeting.started_at.desc())).all()
        return [_meeting_dict(m) for m in rows]


@api.get("/meetings/{meeting_id}")
def get_meeting(meeting_id: int) -> dict:
    with session() as s:
        m = _get(s, meeting_id)
        segs = s.exec(
            select(Segment).where(Segment.meeting_id == meeting_id).order_by(Segment.start)
        ).all()
        return {
            **_meeting_dict(m),
            "summary": json.loads(m.summary_json) if m.summary_json else None,
            "segments": [
                {"id": g.id, "speaker": g.speaker, "channel": g.channel, "start": g.start, "end": g.end, "text": g.text}
                for g in segs
            ],
            "live": manager.live_status(meeting_id),
            "backlog": worker.backlog(meeting_id),
        }


class PatchRequest(BaseModel):
    title: str


@api.patch("/meetings/{meeting_id}")
def rename_meeting(meeting_id: int, req: PatchRequest) -> dict:
    with session() as s:
        _get(s, meeting_id)
    _set(meeting_id, title=req.title.strip(), title_source="user")
    return {"ok": True}


@api.delete("/meetings/{meeting_id}")
def delete_meeting(meeting_id: int) -> dict:
    if manager.live and manager.live.id == meeting_id:
        raise HTTPException(409, "Stop the recording first")
    with session() as s:
        m = _get(s, meeting_id)
        s.exec(delete(Segment).where(Segment.meeting_id == meeting_id))
        s.delete(m)
        s.commit()
    shutil.rmtree(meeting_dir(meeting_id), ignore_errors=True)
    return {"ok": True}


@api.post("/meetings/{meeting_id}/summarize")
def resummarize(meeting_id: int) -> dict:
    with session() as s:
        m = _get(s, meeting_id)
        if m.status in ("recording", "transcribing", "summarizing"):
            raise HTTPException(409, f"Meeting is {m.status}")
    _set(meeting_id, status="summarizing", error=None)
    threading.Thread(target=summarize_meeting, args=(meeting_id,), daemon=True).start()
    return {"ok": True}


class AskRequest(BaseModel):
    question: str


@api.post("/meetings/{meeting_id}/ask")
def ask(meeting_id: int, req: AskRequest) -> dict:
    with session() as s:
        _get(s, meeting_id)
    try:
        return {"answer": summ.ask(meeting_id, req.question)}
    except Exception as e:
        raise HTTPException(502, f"LLM call failed: {e}")


@api.get("/meetings/{meeting_id}/export.md", response_class=PlainTextResponse)
def export_markdown(meeting_id: int) -> str:
    with session() as s:
        m = _get(s, meeting_id)
    out = [f"# {m.title}", "", f"_{iso(m.started_at)} · {int(m.duration_s // 60)} min_", ""]
    sm = json.loads(m.summary_json) if m.summary_json else None
    if sm:
        for sec in sm.get("summary", []):
            out += [f"## {sec.get('title', '')}", ""]
            out += [f"- **{p.get('label', '')}**: {p.get('detail', '')}" for p in sec.get("points", [])]
            out.append("")
        if sm.get("decisions"):
            out += ["## Decisions", ""] + [f"- {d}" for d in sm["decisions"]] + [""]
        if sm.get("action_items"):
            out += ["## Action items", ""]
            for a in sm["action_items"]:
                who = f" ({a['assignee']})" if a.get("assignee") else ""
                out.append(f"- [ ] {a.get('text', '')}{who}")
            out.append("")
        if sm.get("follow_ups"):
            out += ["## Follow-ups", ""] + [f"- {q}" for q in sm["follow_ups"]] + [""]
    out += ["## Transcript", "", summ.transcript_text(meeting_id)]
    return "\n".join(out)


class SettingsRequest(BaseModel):
    auto_record: str


@api.get("/settings")
def get_settings() -> dict:
    try:
        g = graph.status()
    except Exception as e:
        g = {"configured": graph.configured(), "signed_in": False, "error": str(e)}
    return {"auto_record": auto_record_mode(), "watcher": watcher.status(), "graph": g}


@api.put("/settings")
def put_settings(req: SettingsRequest) -> dict:
    if req.auto_record not in ("auto", "ask", "off"):
        raise HTTPException(400, "auto_record must be auto, ask or off")
    set_pref("auto_record", req.auto_record)
    return get_settings()


@api.post("/graph/login")
def graph_login() -> dict:
    if not graph.configured():
        raise HTTPException(400, "Set GRAPH_CLIENT_ID in backend/.env first (see README)")
    try:
        return graph.begin_login()
    except Exception as e:
        raise HTTPException(502, str(e))


@api.get("/graph/login/browser", include_in_schema=False)
def graph_login_browser():
    if not graph.configured():
        raise HTTPException(400, "Set GRAPH_CLIENT_ID in backend/.env first (see README)")
    return RedirectResponse(graph.begin_browser_login())


@api.get("/graph/callback", include_in_schema=False)
def graph_callback(request: Request):
    try:
        graph.finish_browser_login(dict(request.query_params))
    except Exception as e:
        return HTMLResponse(f"<p>Sign-in failed: {html.escape(str(e))}</p><p><a href='/?view=settings'>Back</a></p>", 400)
    return RedirectResponse("/?view=settings")


@api.post("/graph/logout")
def graph_logout() -> dict:
    graph.logout()
    return graph.status()


@api.get("/graph/now")
def graph_now() -> dict:
    """The calendar event you're in right now: for checking the setup."""
    try:
        return {"event": graph.current_event()}
    except Exception as e:
        raise HTTPException(502, str(e))


app.include_router(api)

# Serve the built frontend (cross/frontend/dist) so one process is the whole app.
DIST = BACKEND_DIR.parent / "frontend" / "dist"
if DIST.is_dir():
    app.mount("/assets", StaticFiles(directory=DIST / "assets"), name="assets")

    @app.get("/{path:path}", include_in_schema=False)
    def spa(path: str):
        f = (DIST / path).resolve()
        if path and f.is_file() and f.is_relative_to(DIST):
            return FileResponse(f)
        return FileResponse(DIST / "index.html")
