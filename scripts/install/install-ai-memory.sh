#!/usr/bin/env bash
# Deploy ai-memory (long-term memory server for AI agents) to the phone.
#
# - installs the cross-built binary to /data/adb/ai-memory
# - initializes the data dir on first run (config.toml, bearer token)
# - writes config.toml: SubQ as the LLM (OpenAI-compatible) and the local
#   candle MiniLM embedder for vectors
# - stores the SubQ key in subq.key (600, read via llm_api_key_file)
# - the service itself is supervised by process-compose (no boot script)
#
# Requires: a built binary (mise run ai-memory-build), root on the phone.

source "$(dirname "$0")/../lib.sh"

connect

DIR=/data/adb/ai-memory
PORT=49374
BIN="$REPO_ROOT/.build/ai-memory-android/aarch64-linux-android/release/ai-memory"

[[ -x "$BIN" ]] || die "ai-memory not built - run: mise run ai-memory-build"
: "${SUBQ_API_KEY_PICO:?missing SUBQ_API_KEY_PICO in .env}"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

cat >"$TMP/config.toml" <<EOF
# ai-memory on the Moto G8 Power (managed by setup-motog8power)

language = "en"
bind = "127.0.0.1:$PORT"
allowed_hosts = ["localhost", "127.0.0.1", "::1", "memory.home.arpa", "memory.local", "motog8power.home.arpa"]
log_level = "info"

# SubQ (OpenAI-compatible) for the optional LLM passes: consolidation, dream,
# query answers. Capture, search and handoffs work with no LLM at all.
llm_provider = "openai-compat"
llm_model = "subq-savant-1.4"
llm_base_url = "https://api.subq.ai/v1"
llm_api_key_file = "subq.key"
llm_compat_strict = true

# Vectors: in-process candle BERT (pure Rust, no ONNX runtime, no GPU).
# all-MiniLM-L6-v2 is 384-dim, ~87 MB of weights fetched once into
# data/models/. Set "none" to keep only full-text search.
embedding_provider = "local"
embedding_model = "all-MiniLM-L6-v2"
EOF

printf '%s\n' "$SUBQ_API_KEY_PICO" >"$TMP/subq.key"

adb_dev push "$BIN" /data/local/tmp/ai-memory >/dev/null
adb_dev push "$TMP/config.toml" /data/local/tmp/ai-memory-config.toml >/dev/null
adb_dev push "$TMP/subq.key" /data/local/tmp/ai-memory-subq.key >/dev/null
VERSION_FILE="$REPO_ROOT/.build/ai-memory-android/VERSION"
[[ -f "$VERSION_FILE" ]] && adb_dev push "$VERSION_FILE" /data/local/tmp/ai-memory-version >/dev/null

adb_root "mkdir -p $DIR/data
  cp /data/local/tmp/ai-memory $DIR/ai-memory
  chmod 755 $DIR/ai-memory
  cp /data/local/tmp/ai-memory-version $DIR/VERSION 2>/dev/null || true
  rm -f /data/local/tmp/ai-memory /data/local/tmp/ai-memory-version"
log "installed $DIR/ai-memory"

# First run: create the data dir layout and the bearer token.
if ! adb_root "test -f $DIR/data/config.toml && echo present" 2>/dev/null | grep -q present; then
	log "initializing $DIR/data"
	adb_root "cd $DIR && HOME=$DIR AI_MEMORY_DATA_DIR=$DIR/data ./ai-memory init" ||
		die "ai-memory init failed"
fi

adb_root "cp /data/local/tmp/ai-memory-config.toml $DIR/data/config.toml
  cp /data/local/tmp/ai-memory-subq.key $DIR/data/subq.key
  chmod 600 $DIR/data/config.toml $DIR/data/subq.key
  chown -R root:root $DIR
  rm -f /data/local/tmp/ai-memory-config.toml /data/local/tmp/ai-memory-subq.key"
log "wrote config.toml (SubQ LLM + local embeddings) and subq.key"

# Restart through process-compose when the project is running.
if pc_running; then
	pc_restart ai-memory || true
	sleep 4
	adb_root "curl -s -o /dev/null -w '%{http_code}' http://127.0.0.1:$PORT/healthz" | grep -qx 200 ||
		warn "ai-memory /healthz did not answer 200 yet - check process-compose logs"
fi
log "ai-memory deployed (web UI once routed: http://memory.home.arpa)"
