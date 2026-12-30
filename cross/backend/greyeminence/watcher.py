"""Starts and stops recordings by itself when a call app takes and releases the mic.

Mirrors the macOS app's MeetingDetectionService:
- a conferencing app holding the mic for `call_start_debounce_s` = a call started
  (so a quick mic test in settings doesn't start a meeting);
- the app releasing it for `call_end_grace_s` = the call ended (rejoining or a
  device switch in between doesn't split the meeting);
- browsers and Discord hold the mic for many things, so they ask first.

A mic "hold" is identified by the app's capture-stream ids. Once a hold has been
handled (recorded, declined, or its recording stopped by hand) it is left alone
until the app lets go of the mic; the next call is a new hold.
"""

from __future__ import annotations

import logging
import threading
import time

from .calls import Call, find_calls, snapshot
from .config import settings
from .db import get_pref
from .notify import notify, open_url
from .pipeline import manager

log = logging.getLogger("greyeminence.watcher")

POLL_S = 2.0


def mode() -> str:
    m = get_pref("auto_record", settings.auto_record)
    return m if m in ("auto", "ask", "off") else "auto"


class CallWatcher:
    def __init__(self) -> None:
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._run, name="call-watcher", daemon=True)
        self.first_seen: dict[frozenset[int], float] = {}
        self.handled: set[frozenset[int]] = set()
        self.asking: set[frozenset[int]] = set()
        self.gone_since: float | None = None
        self.calls: list[Call] = []
        self.error: str | None = None
        # The poll loop and notification-click threads both change hold state.
        self._lock = threading.RLock()

    def start(self) -> None:
        self._thread.start()

    def stop(self) -> None:
        self._stop.set()

    def status(self) -> dict:
        return {
            "mode": mode(),
            "calls": [{"app": c.profile.name, "label": c.app_label, "mic": c.mic_source} for c in self.calls],
            "error": self.error,
        }

    def _run(self) -> None:
        while not self._stop.wait(POLL_S):
            try:
                with self._lock:
                    self._tick()
                self.error = None
            except Exception as e:
                if self.error != str(e):
                    log.exception("call watcher tick failed")
                self.error = str(e)

    def _tick(self) -> None:
        now = time.monotonic()
        calls = find_calls(snapshot())
        self.calls = calls
        holds = {c.capture_nodes for c in calls}

        # Forget holds that ended.
        for h in list(self.first_seen):
            if h not in holds:
                self.first_seen.pop(h, None)
        self.handled &= holds
        self.asking &= holds
        for h in holds:
            self.first_seen.setdefault(h, now)

        live = manager.live
        if live:
            if live.auto:
                still_on = any(c.profile.name == live.app for c in calls)
                if still_on:
                    self.gone_since = None
                elif self.gone_since is None:
                    self.gone_since = now
                elif now - self.gone_since >= settings.call_end_grace_s:
                    self.gone_since = None
                    self._auto_stop(live.id)
            # Whatever happens to this recording, the holds it overlaps are done.
            self.handled |= holds
            return
        self.gone_since = None

        m = mode()
        if m == "off":
            return
        for c in calls:
            h = c.capture_nodes
            if h in self.handled or h in self.asking:
                continue
            if now - self.first_seen[h] < settings.call_start_debounce_s:
                continue
            if m == "ask" or c.profile.ask:
                self.asking.add(h)
                self._ask(c)
            else:
                self.handled.add(h)
                self._auto_start(c)
            return  # one meeting at a time

    # --- actions ---------------------------------------------------------------

    def _auto_start(self, c: Call) -> None:
        try:
            mid = manager.start("", c.mic_source, None, True, profile=c.profile, auto=True)
        except Exception as e:
            log.exception("auto-start failed")
            notify("Couldn't record the call", str(e)[:200], urgency="critical")
            return
        log.info("auto-started meeting %s for %s (mic %s)", mid, c.app_label, c.mic_source)

        def on_action(key: str) -> None:
            if key == "stop":
                live = manager.live
                if live and live.id == mid:
                    manager.stop(mid)
            elif key == "open":
                open_url(f"{settings.public_url}/?meeting={mid}")

        notify(
            f"Recording your {c.profile.name} call",
            "Transcribing on this computer. It stops by itself when the call ends.",
            actions={"open": "Open", "stop": "Stop recording"},
            on_action=on_action,
        )

    def _ask(self, c: Call) -> None:
        h = c.capture_nodes

        def on_action(key: str) -> None:
            with self._lock:
                self.asking.discard(h)
                self.handled.add(h)
                go = key == "record" and h in self.first_seen and not manager.live
            if go:
                self._auto_start(c)

        what = "Your browser" if c.profile.name == "Browser" else c.app_label
        notify(
            f"{what} is using the microphone",
            "Is this a call you want transcribed?",
            actions={"record": "Record it", "ignore": "Not now"},
            on_action=on_action,
        )

    def _auto_stop(self, meeting_id: int) -> None:
        try:
            manager.stop(meeting_id)
        except LookupError:
            return
        log.info("auto-stopped meeting %s", meeting_id)
        notify("Call ended: recording saved", "Summarizing now; you'll get another notice when it's ready.")


watcher = CallWatcher()
