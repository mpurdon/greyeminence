#!/usr/bin/env bash
# Install Grey Eminence on an Ubuntu/Debian desktop, from nothing, in one go.
#
#   curl -fsSL https://raw.githubusercontent.com/smitty-nieto/greyeminence/linux-port/cross/bootstrap.sh | bash
#
# Optional settings, put before `bash`:
#   GE_GRAPH_CLIENT_ID=… GE_GRAPH_TENANT=…   Microsoft 365 calendar (same Entra app for everyone in a tenant)
#   GE_MODEL=qwen4:35b-a3b                   Ollama model for summaries
#   GE_DIR=~/greyeminence  GE_REPO=…  GE_BRANCH=…
#
# Safe to run again: it skips what is already there and updates the checkout.
# Asks for your password (sudo) to install packages and Ollama. Run it as yourself, not root.
set -euo pipefail

REPO="${GE_REPO:-https://github.com/smitty-nieto/greyeminence.git}"
BRANCH="${GE_BRANCH:-linux-port}"
DEST="${GE_DIR:-$HOME/greyeminence}"
MODEL="${GE_MODEL:-qwen4:35b-a3b}"

say()  { printf '\n\033[1;34m==>\033[0m %s\n' "$*"; }
warn() { printf '\033[1;33mwarning:\033[0m %s\n' "$*"; }
die()  { printf '\033[1;31merror:\033[0m %s\n' "$*" >&2; exit 1; }

# Everything runs inside main(), called on the last line: with `curl | bash`, bash
# reads the script from the same pipe, so it must have read all of it before any
# command that touches stdin runs.
main() {
  [ "$(id -u)" -ne 0 ] || die "run this as your normal user, not root (it installs a per-user service)"
  command -v apt-get >/dev/null || die "this installer is for Ubuntu/Debian. Elsewhere, install by hand (see cross/README.md)"

  say "System packages"
  # `sudo env VAR=…`, not `sudo -E`: Ubuntu 25.10+ ships sudo-rs, which ignores -E.
  sudo env DEBIAN_FRONTEND=noninteractive apt-get update -qq </dev/null
  # pulseaudio-utils = pactl/parec (talks to PipeWire), pipewire-bin = pw-dump/pw-link, libnotify-bin = notify-send
  sudo env DEBIAN_FRONTEND=noninteractive apt-get install -y -qq git curl ffmpeg pulseaudio-utils pipewire-bin libnotify-bin unzip </dev/null >/dev/null

  say "Audio server"
  grep -q PipeWire <<< "$(pactl info 2>/dev/null)" \
    || die "the audio server isn't PipeWire (needed for call capture). Ubuntu 22.10+ uses it by default; 22.04 needs switching."
  echo "PipeWire: ok"

  say "GPU"
  if command -v nvidia-smi >/dev/null && nvidia-smi >/dev/null 2>&1; then
    nvidia-smi --query-gpu=name,driver_version,memory.total --format=csv,noheader
    drv=$(nvidia-smi --query-gpu=driver_version --format=csv,noheader | head -1 | cut -d. -f1)
    [ "${drv:-0}" -ge 570 ] || warn "driver $drv is older than 570; RTX 50-series cards need 570+ for CUDA 12.8. Whisper will fall back to the CPU."
  else
    warn "no working NVIDIA driver found: transcription will run on the CPU and summaries will be slow."
  fi

  say "uv (Python)"
  export PATH="$HOME/.local/bin:$HOME/.bun/bin:$PATH"
  command -v uv >/dev/null || curl -LsSf https://astral.sh/uv/install.sh | sh
  uv --version

  say "bun (UI build)"
  command -v bun >/dev/null || curl -fsSL https://bun.sh/install | bash
  bun --version

  say "Ollama"
  command -v ollama >/dev/null || curl -fsSL https://ollama.com/install.sh | sh
  for _ in $(seq 1 30); do curl -sf http://localhost:11434/api/version >/dev/null && break; sleep 1; done
  curl -sf http://localhost:11434/api/version >/dev/null || die "Ollama isn't answering on localhost:11434 (systemctl status ollama)"
  if grep -qx "$MODEL" <<< "$(ollama list | awk '{print $1}')"; then
    echo "$MODEL: already pulled"
  else
    echo "pulling $MODEL (tens of GB, this takes a while)…"
    ollama pull "$MODEL"
  fi

  say "Grey Eminence → $DEST"
  if [ -d "$DEST/.git" ]; then
    git -C "$DEST" fetch -q origin "$BRANCH"
    git -C "$DEST" checkout -q "$BRANCH"
    git -C "$DEST" pull -q --ff-only origin "$BRANCH" \
      || die "couldn't update $DEST (local changes or commits?). See: git -C $DEST status"
  else
    git clone -q --branch "$BRANCH" "$REPO" "$DEST"
  fi
  git -C "$DEST" log --oneline -1

  env_file="$DEST/cross/backend/.env"
  set_env() {  # set_env KEY VALUE: replace or append
    [[ "$2" =~ ^[A-Za-z0-9._:/@-]*$ ]] || die "$1 has characters a setting can't hold: $2"
    if grep -q "^$1=" "$env_file"; then sed -i "s|^$1=.*|$1=$2|" "$env_file"; else echo "$1=$2" >> "$env_file"; fi
  }
  [ -f "$env_file" ] || cp "$DEST/cross/backend/.env.example" "$env_file"
  # Only when asked: a rerun must not undo a model chosen by hand in .env.
  [ -n "${GE_MODEL:-}" ] && set_env OLLAMA_MODEL "$GE_MODEL"
  [ -n "${GE_GRAPH_CLIENT_ID:-}" ] && set_env GRAPH_CLIENT_ID "$GE_GRAPH_CLIENT_ID"
  [ -n "${GE_GRAPH_TENANT:-}" ] && set_env GRAPH_TENANT "$GE_GRAPH_TENANT"
  echo "settings: $env_file"

  say "Login service"
  "$DEST/cross/install-service.sh"

  say "Waiting for it to come up (the first start downloads the Whisper model, ~1.6 GB)"
  for _ in $(seq 1 300); do curl -sf http://localhost:8000/api/health >/dev/null && break; sleep 2; done
  if curl -sf http://localhost:8000/api/health >/dev/null; then
    health=$(curl -s http://localhost:8000/api/health); echo "$health"
    if grep -q '(cpu)' <<< "$health" && command -v nvidia-smi >/dev/null && nvidia-smi >/dev/null 2>&1; then
      warn "there is an NVIDIA GPU but Whisper started on the CPU. The reason:"
      journalctl --user -u greyeminence -b --no-pager | grep -iE 'could not start on the gpu|cuda|cudnn|cublas' | tail -3 || true
      echo "GPU memory in use: $(nvidia-smi --query-gpu=memory.used,memory.total --format=csv,noheader)"
      ollama ps 2>/dev/null || true
    fi
    local m365="open http://localhost:8000/?view=settings and sign in"
    [ -n "${GE_GRAPH_CLIENT_ID:-}" ] || m365="set GE_GRAPH_CLIENT_ID and GE_GRAPH_TENANT, run this again, then $m365"
    echo
    echo "Done. Grey Eminence runs at http://localhost:8000 and starts at every login."
    echo "- Calls in Teams, Zoom, Webex or Slack now record by themselves (Settings → Calls to change that)."
    echo "- Microsoft 365: $m365."
    echo "- Logs: journalctl --user -u greyeminence -f"
  else
    warn "not answering yet. Check: journalctl --user -u greyeminence -e"
  fi
}

main "$@"
