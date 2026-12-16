import logging
import re
import subprocess
import threading
from dataclasses import dataclass

import numpy as np
from faster_whisper import WhisperModel

from .config import settings

log = logging.getLogger("greyeminence.transcribe")

SAMPLE_RATE = 16000

_model: WhisperModel | None = None
_device = "unloaded"
_lock = threading.Lock()

# After a fallback to the CPU because the GPU was full (an LLM loaded first),
# keep checking for room and move back. Without this, Whisper stays on the CPU
# until the service restarts.
GPU_RETRY_S = 30
# large-v3-turbo in float16 is about 1.6 GB of weights plus working memory.
GPU_NEEDED_MB = 2600
_retry_wake = threading.Event()
_retry_thread: threading.Thread | None = None


def _cuda_available() -> bool:
    try:
        import ctranslate2

        return ctranslate2.get_cuda_device_count() > 0
    except Exception:
        return False


def _compute_type(device: str) -> str:
    ct = settings.whisper_compute_type
    # float16 needs a GPU; int8 is the fast choice on a CPU. A GPU-only type set
    # explicitly must not stop the CPU fallback from working.
    if ct == "auto" or (device == "cpu" and "16" in ct):
        return "float16" if device == "cuda" else "int8"
    return ct


def get_model() -> WhisperModel:
    global _model, _device
    with _lock:
        if _model is None:
            device = settings.whisper_device
            if device == "auto":
                device = "cuda" if _cuda_available() else "cpu"
            try:
                _model = WhisperModel(settings.whisper_model, device=device, compute_type=_compute_type(device))
            except (RuntimeError, ValueError) as e:
                if device != "cuda":
                    raise
                # No driver, out of VRAM, CUDA libraries missing: run on the CPU instead of not at all.
                log.warning("Whisper could not start on the GPU (%s); falling back to the CPU", e)
                device = "cpu"
                _model = WhisperModel(settings.whisper_model, device="cpu", compute_type=_compute_type("cpu"))
                _start_gpu_retry()
            _device = device
            log.info("Whisper %s on %s (%s)", settings.whisper_model, device, _compute_type(device))
    return _model


def device() -> str:
    return _device


def wake_gpu_retry() -> None:
    """A recording is starting: if Whisper is waiting to get back on the GPU, check now."""
    _retry_wake.set()


def _gpu_free_mb() -> int | None:
    try:
        out = subprocess.run(
            ["nvidia-smi", "--query-gpu=memory.free", "--format=csv,noheader,nounits"],
            capture_output=True, text=True, timeout=10, check=True,
        ).stdout
        return int(out.split()[0])
    except (OSError, subprocess.SubprocessError, ValueError, IndexError):
        return None  # no nvidia-smi: just try the load


def _start_gpu_retry() -> None:
    global _retry_thread
    if _retry_thread is None:
        _retry_thread = threading.Thread(target=_gpu_retry_loop, name="whisper-gpu-retry", daemon=True)
        _retry_thread.start()


def _gpu_retry_loop() -> None:
    global _model, _device
    while True:
        _retry_wake.wait(GPU_RETRY_S)
        _retry_wake.clear()
        free = _gpu_free_mb()
        if free is not None and free < GPU_NEEDED_MB:
            continue  # checking first, so a load that can't fit doesn't leave half-allocated memory behind
        try:
            gpu_model = WhisperModel(settings.whisper_model, device="cuda", compute_type=_compute_type("cuda"))
        except Exception as e:  # noqa: BLE001  any failure must leave the loop running, not end it
            log.info("Whisper still can't move to the GPU (%s); trying again in %ss", e, GPU_RETRY_S)
            continue
        with _lock:
            # Chunks already being transcribed finish on the CPU model they hold.
            _model, _device = gpu_model, "cuda"
        log.info("Whisper moved back to the GPU (%s free before loading)", f"{free} MB" if free is not None else "unknown")
        return


@dataclass
class Piece:
    start: float
    end: float
    text: str


# Whisper's stock outputs. On real Teams calls about 1 chunk in 13 of the far
# side came back as only "Thank you.", even with a voice in it, so a loudness gate
# doesn't catch them. A decode retry only got back filler ("Thanks.", "Oh"), so a
# chunk that is only one of these is dropped, as in the Mac app
# (HighQualityTranscriber.silenceHallucinations).
STOCK_PHRASES = frozenset({
    "thank you", "thank you very much", "thank you so much", "thanks for watching",
    "you", "bye", "music", "",
})


def _is_stock(text: str) -> bool:
    # \w keeps letters of every script: only punctuation and symbols ("...", "♪")
    # reduce to "", so a transcript in another language is never mistaken for one.
    return re.sub(r"[^\w ]", "", text.lower()).strip() in STOCK_PHRASES


def transcribe_array(audio: np.ndarray) -> list[Piece]:
    """16 kHz mono float32 in, timed text out (times relative to the array)."""
    segments, _ = get_model().transcribe(
        audio,
        language=settings.whisper_language or None,
        beam_size=settings.whisper_beam_size,
        # Silero VAD trims silence, which also stops most "Thank you."s out of silence.
        vad_filter=True,
        vad_parameters={"min_silence_duration_ms": 500},
        # Each chunk stands alone: carrying text over makes hallucinations repeat.
        condition_on_previous_text=False,
    )
    out = []
    for s in segments:
        text = s.text.strip()
        if not text:
            continue
        if s.no_speech_prob > 0.6 and s.avg_logprob < -1.0:
            continue
        out.append(Piece(s.start, s.end, text))
    if out and all(_is_stock(p.text) for p in out):
        log.info("Dropped a chunk that was only %r", " ".join(p.text for p in out))
        return []
    return out
