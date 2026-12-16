"""Microsoft 365 calendar (Microsoft Graph): the meeting you're in right now.

Device-code sign-in, so no redirect URI or local web server is needed: the UI
shows a code, you enter it at microsoft.com/devicelogin once, and the refresh
token is cached in data/graph_token_cache.json (mode 600).

Needs an Entra app registration with public client flows enabled and the
delegated permissions Calendars.Read + User.Read; see cross/README.md.
"""

from __future__ import annotations

import logging
import os
import threading
from datetime import datetime, timedelta, timezone

import httpx

from .config import settings

log = logging.getLogger("greyeminence.graph")

SCOPES = ["Calendars.Read", "User.Read"]
GRAPH = "https://graph.microsoft.com/v1.0"

_lock = threading.Lock()
_app = None
_cache = None
_flow: dict | None = None  # the device-code sign-in in progress
_flow_error: str | None = None


def configured() -> bool:
    return bool(settings.graph_client_id)


def _cache_path():
    return settings.path(settings.data_dir) / "graph_token_cache.json"


def _get_app():
    global _app, _cache
    import msal

    with _lock:
        if _app is None:
            _cache = msal.SerializableTokenCache()
            p = _cache_path()
            if p.exists():
                _cache.deserialize(p.read_text())
            _app = msal.PublicClientApplication(
                settings.graph_client_id,
                authority=f"https://login.microsoftonline.com/{settings.graph_tenant}",
                token_cache=_cache,
            )
    return _app


def _save_cache() -> None:
    if _cache is not None and _cache.has_state_changed:
        p = _cache_path()
        p.parent.mkdir(parents=True, exist_ok=True)
        fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        os.fchmod(fd, 0o600)  # O_CREAT's mode doesn't apply to a file that already existed
        with os.fdopen(fd, "w") as f:
            f.write(_cache.serialize())


def status() -> dict:
    if not configured():
        return {"configured": False, "signed_in": False}
    accounts = _get_app().get_accounts()
    out = {
        "configured": True,
        "signed_in": bool(accounts),
        "account": accounts[0].get("username") if accounts else None,
        "error": _flow_error,
    }
    if _flow and not accounts:
        out["pending"] = {
            "user_code": _flow.get("user_code"),
            "verification_uri": _flow.get("verification_uri"),
            "message": _flow.get("message"),
        }
    return out


def begin_login() -> dict:
    """Start device-code sign-in; a thread waits for the user to finish it."""
    global _flow, _flow_error
    app = _get_app()
    flow = app.initiate_device_flow(scopes=SCOPES)
    if "user_code" not in flow:
        raise RuntimeError(flow.get("error_description") or "could not start sign-in")
    _flow, _flow_error = flow, None

    def wait() -> None:
        global _flow, _flow_error
        result = app.acquire_token_by_device_flow(flow)  # blocks until done or expired
        if "access_token" in result:
            _save_cache()
            _remember_me()
        else:
            _flow_error = result.get("error_description") or result.get("error")
            log.warning("graph sign-in failed: %s", _flow_error)
        _flow = None

    threading.Thread(target=wait, name="graph-login", daemon=True).start()
    return status()


_auth_flow: dict | None = None  # browser sign-in in progress


def redirect_uri() -> str:
    return f"{settings.public_url.rstrip('/')}/api/graph/callback"


def begin_browser_login() -> str:
    """Authorization-code + PKCE sign-in: returns the Microsoft URL to open.

    Preferred over the device code, which Conditional Access often blocks.
    Needs redirect_uri() registered under "Mobile and desktop applications".
    """
    global _auth_flow, _flow_error
    _auth_flow = _get_app().initiate_auth_code_flow(SCOPES, redirect_uri=redirect_uri())
    _flow_error = None
    return _auth_flow["auth_uri"]


def finish_browser_login(params: dict) -> None:
    global _auth_flow, _flow_error
    if not _auth_flow:
        raise RuntimeError("No sign-in in progress; start it again from Settings")
    result = _get_app().acquire_token_by_auth_code_flow(_auth_flow, params)
    _auth_flow = None
    if "access_token" not in result:
        _flow_error = result.get("error_description") or result.get("error") or "sign-in failed"
        raise RuntimeError(_flow_error)
    _save_cache()
    _remember_me()


def logout() -> None:
    app = _get_app()
    for a in app.get_accounts():
        app.remove_account(a)
    _cache_path().unlink(missing_ok=True)


def _token() -> str | None:
    if not configured():
        return None
    app = _get_app()
    accounts = app.get_accounts()
    if not accounts:
        return None
    r = app.acquire_token_silent(SCOPES, account=accounts[0])
    _save_cache()
    return r.get("access_token") if r else None


def _get(path: str, params: dict | None = None) -> dict | None:
    tok = _token()
    if not tok:
        return None
    r = httpx.get(
        f"{GRAPH}{path}",
        params=params,
        headers={"Authorization": f"Bearer {tok}", "Prefer": 'outlook.timezone="UTC"'},
        timeout=15,
    )
    r.raise_for_status()
    return r.json()


def _remember_me() -> None:
    """Store the signed-in user's name so the summary can say who "Me" is."""
    from .db import set_pref

    try:
        me = _get("/me", {"$select": "displayName,mail,userPrincipalName"})
        if me:
            set_pref("me_name", me.get("displayName") or "")
            set_pref("me_email", (me.get("mail") or me.get("userPrincipalName") or "").lower())
    except Exception:
        log.exception("could not read /me")


def _parse(dt: str) -> datetime:
    # Graph returns e.g. 2026-12-16T19:00:00.0000000 (UTC, given the Prefer header)
    return datetime.strptime(dt[:19], "%Y-%m-%dT%H:%M:%S").replace(tzinfo=timezone.utc)


def current_event(now: datetime | None = None) -> dict | None:
    """The calendar event you are most plausibly in at `now`, or None."""
    now = now or datetime.now(timezone.utc)
    fmt = "%Y-%m-%dT%H:%M:%S"
    data = _get(
        "/me/calendarView",
        {
            "startDateTime": (now - timedelta(hours=2)).strftime(fmt),
            "endDateTime": (now + timedelta(minutes=30)).strftime(fmt),
            "$select": "subject,start,end,attendees,organizer,isOnlineMeeting,onlineMeetingProvider,isCancelled,isAllDay,showAs",
            "$top": "50",
        },
    )
    if not data:
        return None
    best, best_key = None, None
    for ev in data.get("value", []):
        if ev.get("isCancelled") or ev.get("isAllDay") or ev.get("showAs") == "free":
            continue
        start, end = _parse(ev["start"]["dateTime"]), _parse(ev["end"]["dateTime"])
        # Joining a bit early or running a bit late both count.
        if not (start - timedelta(minutes=10) <= now <= end + timedelta(minutes=15)):
            continue
        key = (not ev.get("isOnlineMeeting"), abs((now - start).total_seconds()))
        if best_key is None or key < best_key:
            best, best_key = ev, key
    if not best:
        return None
    people = []
    org = (best.get("organizer") or {}).get("emailAddress") or {}
    for a in [{"emailAddress": org, "type": "organizer"}] + (best.get("attendees") or []):
        e = a.get("emailAddress") or {}
        if not e.get("address") and not e.get("name"):
            continue
        if any(p["email"] == (e.get("address") or "").lower() for p in people):
            continue
        if a.get("type") == "resource":
            continue  # meeting rooms
        people.append({"name": e.get("name") or e.get("address"), "email": (e.get("address") or "").lower()})
    return {"subject": best.get("subject") or "", "attendees": people}
