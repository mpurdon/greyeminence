"""Desktop notifications (libnotify `notify-send`) with clickable actions."""

from __future__ import annotations

import logging
import shutil
import subprocess
import threading
from collections.abc import Callable

log = logging.getLogger("greyeminence.notify")


def notify(
    summary: str,
    body: str = "",
    actions: dict[str, str] | None = None,
    on_action: Callable[[str], None] | None = None,
    urgency: str = "normal",
    icon: str = "audio-input-microphone",
) -> None:
    """Show a notification. With actions, waits in a thread and calls on_action(key)."""
    if not shutil.which("notify-send"):
        return
    cmd = ["notify-send", "--app-name=Grey Eminence", f"--icon={icon}", f"--urgency={urgency}"]
    for key, label in (actions or {}).items():
        cmd.append(f"--action={key}={label}")
    cmd += [summary, body]

    def run() -> None:
        try:
            # Without actions notify-send returns at once; with them it blocks until
            # the user clicks or dismisses (the notification can sit in the tray).
            r = subprocess.run(cmd, capture_output=True, text=True, timeout=None if actions else 10)
            key = r.stdout.strip()
            if key and on_action:
                on_action(key)
        except Exception:
            log.exception("notification failed")

    if actions:
        threading.Thread(target=run, name="notify", daemon=True).start()
    else:
        run()


def open_url(url: str) -> None:
    try:
        subprocess.Popen(["xdg-open", url], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    except OSError:
        log.exception("xdg-open failed")
