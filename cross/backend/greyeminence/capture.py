"""Native audio capture on Linux via PipeWire's PulseAudio layer (`parec`).

Each source (the mic, and the monitor of the output device — i.e. what the
other people on a call sound like) is captured as its own 16 kHz mono stream.
Keeping them apart is what lets us label the mic "Me" and the rest "Them"
without any speaker-recognition model.
"""

from __future__ import annotations

import json
import subprocess
import threading
import time
import wave
from collections.abc import Callable
from pathlib import Path

import numpy as np

from .config import settings
from .transcribe import SAMPLE_RATE

READ_BYTES = SAMPLE_RATE // 10 * 2  # 100 ms of s16 mono


def list_sources() -> list[dict]:
    """Every capture source PipeWire knows about, monitors included."""
    out = subprocess.run(
        ["pactl", "-f", "json", "list", "sources"],
        capture_output=True, text=True, timeout=5, check=True,
    ).stdout
    result = []
    for s in json.loads(out):
        props = s.get("properties") or {}
        result.append(
            {
                "name": s["name"],
                "description": s.get("description") or s["name"],
                "is_monitor": props.get("device.class") == "monitor",
                "state": s.get("state"),
            }
        )
    return result


def default_devices() -> dict:
    def get(what: str) -> str | None:
        try:
            r = subprocess.run(["pactl", what], capture_output=True, text=True, timeout=5)
            return r.stdout.strip() or None
        except (OSError, subprocess.SubprocessError):
            return None

    return {"source": get("get-default-source"), "sink": get("get-default-sink")}


class SourceCapture:
    """One PipeWire source -> float32 blocks handed to `on_audio`, plus a WAV copy."""

    def __init__(
        self,
        device: str,
        label: str,
        on_audio: Callable[[np.ndarray], None],
        wav_path: Path | None,
    ):
        self.device = device
        self.label = label
        self.on_audio = on_audio
        self.wav_path = wav_path
        self.level = 0.0  # RMS of the last block, for the UI meter
        self.samples = 0
        self.error: str | None = None
        self._proc: subprocess.Popen | None = None
        self._thread: threading.Thread | None = None
        self._wav: wave.Wave_write | None = None

    def start(self) -> None:
        self._proc = subprocess.Popen(
            [
                "parec",
                "-d", self.device,
                "--format=s16le", f"--rate={SAMPLE_RATE}", "--channels=1", "--raw",
                # Without this parec buffers for seconds before writing anything.
                "--latency-msec=100",
                "--client-name=Grey Eminence",
                f"--stream-name=Grey Eminence ({self.label})",
            ],
            stdout=subprocess.PIPE,
            stderr=subprocess.PIPE,
        )
        time.sleep(0.3)
        if self._proc.poll() is not None:
            err = self._proc.stderr.read().decode(errors="replace").strip()
            raise RuntimeError(f"could not open {self.label} source '{self.device}': {err}")
        if self.wav_path:
            self._wav = wave.open(str(self.wav_path), "wb")
            self._wav.setnchannels(1)
            self._wav.setsampwidth(2)
            self._wav.setframerate(SAMPLE_RATE)
        self._thread = threading.Thread(target=self._run, name=f"capture-{self.label}", daemon=True)
        self._thread.start()

    def _run(self) -> None:
        assert self._proc and self._proc.stdout
        while True:
            buf = self._proc.stdout.read(READ_BYTES)
            if not buf:
                break
            buf = buf[: len(buf) // 2 * 2]
            if self._wav:
                self._wav.writeframes(buf)
            x = np.frombuffer(buf, dtype=np.int16).astype(np.float32) / 32768.0
            self.samples += len(x)
            self.level = float(np.sqrt(np.mean(x * x))) if len(x) else 0.0
            try:
                self.on_audio(x)
            except Exception as e:  # never let a consumer bug kill capture
                self.error = f"consumer error: {e}"
        rc = self._proc.wait()
        if rc not in (0, -15) and not self.error:
            self.error = self._proc.stderr.read().decode(errors="replace").strip() or f"parec exited {rc}"

    def stop(self) -> None:
        if self._proc and self._proc.poll() is None:
            self._proc.terminate()
        if self._thread:
            self._thread.join(timeout=5)
        if self._wav:
            self._wav.close()
            self._wav = None


class Segmenter:
    """Cuts a continuous stream into utterance-sized chunks at natural pauses.

    Whisper is far more accurate on whole phrases than on fixed 6 s slices that
    split words in half. A chunk is emitted once it is at least `chunk_min_s`
    long and followed by `pause_s` of quiet, or when it reaches `chunk_max_s`.
    Pure silence is never emitted (that is where Whisper hallucinates).
    """

    FRAME = 480  # 30 ms

    def __init__(self, emit: Callable[[float, np.ndarray], None]):
        self.emit = emit
        self.frames: list[np.ndarray] = []
        self.start_sample = 0  # absolute position of frames[0] in the stream
        self.voiced = False
        self.silent_frames = 0
        self.noise = settings.silence_rms
        self._rest = np.empty(0, dtype=np.float32)
        self._lock = threading.Lock()

    def push(self, x: np.ndarray) -> None:
        with self._lock:
            x = np.concatenate([self._rest, x]) if len(self._rest) else x
            n = len(x) // self.FRAME
            self._rest = x[n * self.FRAME :].copy()
            min_f = int(settings.chunk_min_s * SAMPLE_RATE / self.FRAME)
            max_f = int(settings.chunk_max_s * SAMPLE_RATE / self.FRAME)
            pause_f = int(settings.pause_s * SAMPLE_RATE / self.FRAME)
            lead_f = int(0.3 * SAMPLE_RATE / self.FRAME)
            for i in range(n):
                f = x[i * self.FRAME : (i + 1) * self.FRAME]
                rms = float(np.sqrt(np.mean(f * f)))
                # Noise floor: falls quickly, rises slowly.
                a = 0.1 if rms < self.noise else 0.002
                self.noise += a * (rms - self.noise)
                thr = max(settings.silence_rms, self.noise * 2.5)
                self.frames.append(f)
                if rms >= thr:
                    self.voiced = True
                    self.silent_frames = 0
                else:
                    self.silent_frames += 1
                k = len(self.frames)
                if not self.voiced and k > lead_f * 3:
                    drop = k - lead_f  # keep a little lead-in before speech starts
                    self.frames = self.frames[drop:]
                    self.start_sample += drop * self.FRAME
                elif (k >= min_f and self.silent_frames >= pause_f) or k >= max_f:
                    self._cut()

    def _cut(self) -> None:
        if self.frames and self.voiced:
            self.emit(self.start_sample / SAMPLE_RATE, np.concatenate(self.frames))
        self.start_sample += len(self.frames) * self.FRAME
        self.frames = []
        self.voiced = False
        self.silent_frames = 0

    def flush(self) -> None:
        with self._lock:
            if len(self._rest):
                self.frames.append(self._rest)
                self._rest = np.empty(0, dtype=np.float32)
            self._cut()
