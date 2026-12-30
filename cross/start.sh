#!/usr/bin/env bash
# Grey Eminence (Linux): build the UI if it changed, then serve everything on one port.
#   ./start.sh            -> http://localhost:8000
#   PORT=8010 ./start.sh
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"
port="${PORT:-8000}"

for bin in uv bun parec pactl ffmpeg; do
  command -v "$bin" >/dev/null || { echo "missing: $bin (see cross/README.md)"; exit 1; }
done
curl -sf http://localhost:11434/api/version >/dev/null || echo "warning: Ollama isn't answering on :11434. Transcription works, summaries won't."

cd "$here/frontend"
if [ ! -d node_modules ]; then bun install; fi
if [ ! -f dist/index.html ] || [ -n "$(find src index.html -newer dist/index.html -print -quit)" ]; then
  bun run build
fi

cd "$here/backend"
uv sync --quiet
echo "Grey Eminence → http://localhost:$port"
exec uv run uvicorn greyeminence.main:app --host 127.0.0.1 --port "$port"
