"""Find calls in progress, and tap a call app's audio, through PipeWire.

Detection follows the macOS app (Services/Audio/MeetingAppRegistry.swift): a
conferencing app holding the microphone *is* a call. Teams, Zoom and friends
open the mic when a call starts and release it when it ends.

The tap records only the call app's own audio. A private null sink is created
for the meeting and the app's playback streams are additionally linked into it
(`pw-link` fans out: the app still plays to your headset as normal). Notification
pings, music and other apps stay out of the "Them" transcript.
"""

from __future__ import annotations

import json
import logging
import subprocess
from dataclasses import dataclass, field

log = logging.getLogger("greyeminence.calls")

SELF_NAME = "Grey Eminence"  # our own parec streams carry this client name
TAP_PREFIX = "greyeminence_call_"


@dataclass(frozen=True)
class AppProfile:
    name: str
    binaries: frozenset[str]
    app_names: frozenset[str]
    # Apps that hold the mic outside actual calls (browsers, Discord): ask first.
    ask: bool = False

    def matches(self, props: dict) -> bool:
        b = (props.get("application.process.binary") or "").lower()
        n = (props.get("application.name") or "").lower()
        return b in self.binaries or n in self.app_names


def _p(name, binaries, app_names=(), ask=False) -> AppProfile:
    return AppProfile(name, frozenset(binaries), frozenset(a.lower() for a in app_names), ask)


PROFILES: list[AppProfile] = [
    _p("Teams", ["teams-for-linux", "teams", "ms-teams", "teams-insiders"], ["Teams for Linux", "Microsoft Teams"]),
    _p("Zoom", ["zoom", "zoom.real", "zoomwebinar"], ["ZOOM VoiceEngine", "Zoom"]),
    _p("Webex", ["webex", "ciscocollabhost"], ["Webex"]),
    _p("Slack", ["slack"], ["Slack"]),
    _p("Discord", ["discord", "discordptb", "discordcanary", "vesktop"], ["Discord", "WEBRTC VoiceEngine"], ask=True),
    _p(
        "Browser",
        ["chrome", "google-chrome", "chromium", "chromium-browser", "msedge", "microsoft-edge", "brave", "firefox", "firefox-bin", "vivaldi-bin"],
        ["Google Chrome", "Chromium", "Microsoft Edge", "Brave", "Firefox", "Vivaldi"],
        ask=True,
    ),
]


def profile_for(props: dict) -> AppProfile | None:
    if props.get("application.name") == SELF_NAME:
        return None
    return next((p for p in PROFILES if p.matches(props)), None)


# --- PipeWire graph snapshot --------------------------------------------------


@dataclass
class Snapshot:
    nodes: dict[int, dict] = field(default_factory=dict)  # id -> props
    ports: dict[int, tuple[int, str, dict]] = field(default_factory=dict)  # id -> (node, direction, props)
    links: list[tuple[int, int, int, int]] = field(default_factory=list)  # (out_node, out_port, in_node, in_port)


def snapshot() -> Snapshot:
    out = subprocess.run(["pw-dump"], capture_output=True, text=True, timeout=10, check=True).stdout
    s = Snapshot()
    for o in json.loads(out):
        info = o.get("info") or {}
        t = o.get("type", "")
        if t == "PipeWire:Interface:Node":
            s.nodes[o["id"]] = info.get("props") or {}
        elif t == "PipeWire:Interface:Port":
            props = info.get("props") or {}
            s.ports[o["id"]] = (props.get("node.id"), info.get("direction"), props)
        elif t == "PipeWire:Interface:Link":
            s.links.append(
                (info.get("output-node-id"), info.get("output-port-id"), info.get("input-node-id"), info.get("input-port-id"))
            )
    return s


@dataclass
class Call:
    profile: AppProfile
    app_label: str  # what the app calls itself, e.g. "Teams for Linux"
    capture_nodes: frozenset[int]  # the app's mic streams: identity of this "hold"
    mic_source: str | None  # the source those streams read from, if linked


def find_calls(s: Snapshot) -> list[Call]:
    """Conferencing apps currently recording from a microphone."""
    by_profile: dict[str, tuple[AppProfile, str, set[int], str | None]] = {}
    for nid, props in s.nodes.items():
        if props.get("media.class") != "Stream/Input/Audio":
            continue
        prof = profile_for(props)
        if not prof:
            continue
        sources = [s.nodes.get(on, {}) for on, _, inn, _ in s.links if inn == nid]
        # A stream fed only by a sink monitor is screen-share audio, not a mic.
        if sources and all(src.get("media.class") == "Audio/Sink" for src in sources):
            continue
        mic = next(
            (src.get("node.name") for src in sources if (src.get("media.class") or "").startswith("Audio/Source")),
            None,
        )
        label = props.get("application.name") or prof.name
        entry = by_profile.setdefault(prof.name, (prof, label, set(), None))
        entry[2].add(nid)
        if mic and not entry[3]:
            by_profile[prof.name] = (entry[0], entry[1], entry[2], mic)
    return [Call(p, label, frozenset(ids), mic) for p, label, ids, mic in by_profile.values()]


# --- the tap ------------------------------------------------------------------


def _pactl(*args: str) -> str:
    return subprocess.run(["pactl", *args], capture_output=True, text=True, timeout=10, check=True).stdout.strip()


def cleanup_stale_taps() -> None:
    """Remove tap sinks left behind by a crash."""
    try:
        for sink in json.loads(_pactl("-f", "json", "list", "sinks")):
            if sink.get("name", "").startswith(TAP_PREFIX) and sink.get("owner_module") is not None:
                _pactl("unload-module", str(sink["owner_module"]))
                log.info("removed stale tap %s", sink["name"])
    except Exception:
        log.exception("stale tap cleanup failed")


class AppAudioTap:
    """A private sink that receives a copy of one app's playback."""

    def __init__(self, profile: AppProfile, meeting_id: int):
        self.profile = profile
        self.sink_name = f"{TAP_PREFIX}{meeting_id}"
        self.module: str | None = None
        self.linked_streams = 0

    @property
    def device(self) -> str:
        return f"{self.sink_name}.monitor"

    def open(self) -> None:
        self.module = _pactl(
            "load-module", "module-null-sink",
            f"sink_name={self.sink_name}", "channels=2", "channel_map=front-left,front-right",
            f"sink_properties=device.description='Grey Eminence ({self.profile.name} capture)'",
        )

    def refresh(self) -> None:
        """Link any of the app's playback ports not yet feeding the tap."""
        s = snapshot()
        sink = next((i for i, p in s.nodes.items() if p.get("node.name") == self.sink_name), None)
        if sink is None:
            return
        ins = {p.get("audio.channel"): pid for pid, (n, d, p) in s.ports.items() if n == sink and d == "input"}
        if not ins:
            return
        existing = {(op, ip) for _, op, inn, ip in s.links if inn == sink}
        streams = [
            nid for nid, props in s.nodes.items()
            if props.get("media.class") == "Stream/Output/Audio" and self.profile.matches(props)
            and props.get("application.name") != SELF_NAME
        ]
        self.linked_streams = len(streams)
        for nid in streams:
            for pid, (n, d, props) in s.ports.items():
                if n != nid or d != "output":
                    continue
                ch = props.get("audio.channel")
                targets = [ins.get("FL"), ins.get("FR")] if ch in (None, "MONO") else [ins.get(ch) or ins.get("FL")]
                for t in targets:
                    if t is not None and (pid, t) not in existing:
                        r = subprocess.run(["pw-link", str(pid), str(t)], capture_output=True, text=True, timeout=5)
                        if r.returncode != 0 and "exists" not in r.stderr.lower():
                            log.warning("pw-link %s -> %s failed: %s", pid, t, r.stderr.strip())

    def close(self) -> None:
        if self.module:
            try:
                _pactl("unload-module", self.module)
            except Exception:
                log.exception("could not unload tap %s", self.sink_name)
            self.module = None
