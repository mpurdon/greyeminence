import logging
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
            _device = device
            log.info("Whisper %s on %s (%s)", settings.whisper_model, device, _compute_type(device))
    return _model


def device() -> str:
    return _device


@dataclass
class Piece:
    start: float
    end: float
    text: str


def transcribe_array(audio: np.ndarray) -> list[Piece]:
    """16 kHz mono float32 in, timed text out (times relative to the array)."""
    segments, _ = get_model().transcribe(
        audio,
        language=settings.whisper_language or None,
        beam_size=settings.whisper_beam_size,
        # Whisper invents "Thank you." out of silence; Silero VAD stops that.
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
    return out
