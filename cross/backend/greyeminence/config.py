from pathlib import Path

from pydantic_settings import BaseSettings, SettingsConfigDict

# cross/backend/ — relative paths in settings resolve against this, so the app
# behaves the same no matter which directory it is launched from.
BACKEND_DIR = Path(__file__).resolve().parent.parent


class Settings(BaseSettings):
    model_config = SettingsConfigDict(env_file=BACKEND_DIR / ".env", extra="ignore")

    # --- Whisper -------------------------------------------------------------
    whisper_model: str = "large-v3-turbo"
    whisper_device: str = "auto"  # auto = the GPU if there is one, else the CPU
    whisper_compute_type: str = "auto"  # auto = float16 on GPU, int8 on CPU
    whisper_language: str = "en"
    whisper_beam_size: int = 5

    # --- LLM -----------------------------------------------------------------
    llm_provider: str = "ollama"
    ollama_url: str = "http://localhost:11434"
    # A mixture-of-experts model (3B active): ~23 GB of VRAM beside Whisper's ~2 GB, and
    # still usable on a CPU. On a smaller GPU try a smaller model, e.g. qwen3.8:27b (17 GB).
    ollama_model: str = "qwen4:35b-a3b"
    # Context window per request. Unset: sized to the transcript (8k..ollama_max_ctx).
    # 0: send none, use the server's OLLAMA_CONTEXT_LENGTH. Ollama reloads a model
    # whenever the requested window differs from the loaded one, so 0 lets this app
    # share a model another tool already has loaded.
    ollama_num_ctx: int | None = None
    ollama_max_ctx: int = 65536

    bedrock_region: str = "us-west-2"
    bedrock_model: str = ""

    # --- Storage -------------------------------------------------------------
    db_path: str = "greyeminence.db"
    data_dir: str = "data"  # per-meeting audio lives in data/meetings/<id>/
    keep_audio: bool = True

    # --- Capture (PipeWire / PulseAudio source names, see `pactl list sources short`)
    mic_source: str = "@DEFAULT_SOURCE@"
    system_source: str = "@DEFAULT_MONITOR@"  # what's playing out of the default output
    me_label: str = "Me"
    them_label: str = "Them"

    # --- Chunking: cut each channel at natural pauses before sending to Whisper
    silence_rms: float = 0.006  # floor for "voiced" (~ -44 dBFS); adapts upward to noise
    chunk_min_s: float = 4.0
    chunk_max_s: float = 25.0
    pause_s: float = 0.6

    # Drop mic segments that are just the speakers bleeding into the mic.
    echo_dedupe: bool = True
    summarize_on_stop: bool = True

    # --- Call watcher: record Teams/Zoom/… calls automatically
    # auto: start on its own (browsers and Discord still ask) · ask: always ask · off
    # The UI's setting overrides this one.
    auto_record: str = "auto"
    call_start_debounce_s: float = 3.0  # mic held this long before it counts as a call
    call_end_grace_s: float = 10.0  # mic released this long before the meeting stops
    # Where "Open" in a notification points.
    public_url: str = "http://localhost:8000"

    # --- Microsoft 365 calendar: meeting titles and attendee names
    graph_client_id: str = ""  # Entra app (client) ID; empty = feature off
    graph_tenant: str = "organizations"  # your tenant ID or domain is better

    cors_origins: list[str] = ["http://localhost:5173"]

    def path(self, p: str) -> Path:
        q = Path(p).expanduser()
        return q if q.is_absolute() else BACKEND_DIR / q


settings = Settings()
