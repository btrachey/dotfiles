#!/bin/zsh
# Set up this Mac as a client of the shared MemPalace (Postgres+pgvector and the
# MCP hub on the Spark box). The pi extension that uses it is version-controlled
# in this repo (pi/extensions/mempalace.ts, linked to ~/.pi/agent/extensions by
# symlinks.sh) — this script only does the machine-local, secret-bearing part.
#
# Idempotent: safe to re-run.
# This repo is PUBLIC and auto-pushed, so nothing secret lives here: the DB
# password and hub token are read from Spark over SSH at run time.
# Needs: Tailscale up, and this Mac's SSH key authorized on Spark.
#
# After this, the extension resolves the machine's agent identity at each pi
# session start from S3 (needs the `personal` AWS profile; see setup.sh).

set -u
SPARK="${MEMPALACE_SPARK:-btrachey@spark-7787.ts.bwt.sh}"
SPARK_HOST="${SPARK#*@}"
MEMPALACE_VERSION="3.12.0"
MP="$HOME/.mempalace"
EXT_DIR="$HOME/.pi/agent/extensions"

export PATH="$HOME/.local/bin:/opt/homebrew/bin:$PATH"
say() { print -P "%F{cyan}[mempalace]%f $*"; }
fail() { print -P "%F{red}[mempalace]%f $*" >&2; exit 1; }

# 1. mempalace CLI (+ Postgres driver), pinned to the hub's version.
#    uv comes from mise's global config (config/mise/config.toml).
UV="$(command -v uv || mise which uv 2>/dev/null)"
[[ -n "$UV" ]] || fail "uv not found — run 'mise install' first"
if [[ "$(mempalace --version 2>/dev/null)" != *"$MEMPALACE_VERSION"* ]]; then
  say "installing mempalace[pgvector]==$MEMPALACE_VERSION"
  "$UV" tool install --force "mempalace[pgvector]==$MEMPALACE_VERSION" || fail "mempalace install failed"
fi

# 2. Secrets from Spark.
if ! ssh -o BatchMode=yes -o ConnectTimeout=10 "$SPARK" true 2>/dev/null; then
  say "can't SSH to $SPARK (Tailscale down, or this Mac's key isn't authorized there)."
  say "fix with: ssh-copy-id $SPARK   — then re-run: zsh ~/.dotfiles/mempalace-setup.sh"
  exit 0
fi
PG_PASSWORD="$(ssh "$SPARK" 'cat ~/.config/mempalace/pg-password')"
HUB_TOKEN="$(ssh "$SPARK" 'cat ~/.mempalace/server/$(~/.venvs/mempalace-pg/bin/python -c "from mempalace.paths import palace_key; import os; print(palace_key(os.path.expanduser(\"~/.mempalace/palace-shared\")))")/token')"
[[ -n "$PG_PASSWORD" && -n "$HUB_TOKEN" ]] || fail "couldn't read the DB password / hub token from $SPARK"
HUB_IP="$(ssh "$SPARK" 'tailscale ip -4' | head -1)"

# 3. Machine-wide mempalace config → the one shared palace; hub endpoint for MCP.
umask 077
mkdir -p "$MP/palace-shared"
PG_PASSWORD="$PG_PASSWORD" SPARK_HOST="$SPARK_HOST" python3 - <<'EOF'
import json, os, urllib.parse
p = os.path.expanduser("~/.mempalace/config.json")
cfg = json.load(open(p)) if os.path.exists(p) else {}
cfg.update({
    "palace_path": os.path.expanduser("~/.mempalace/palace-shared"),
    "backend": "pgvector",
    "pgvector_dsn": "postgresql://mempalace:%s@%s:5432/mempalace"
        % (urllib.parse.quote(os.environ["PG_PASSWORD"], safe=""), os.environ["SPARK_HOST"]),
    "pgvector_shared_namespace": "btrachey",
    "embedding_model": "minilm",
})
fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    json.dump(cfg, f, indent=2)
EOF
HUB_TOKEN="$HUB_TOKEN" HUB_IP="$HUB_IP" python3 - <<'EOF'
import json, os
p = os.path.expanduser("~/.mempalace/hub.json")
fd = os.open(p, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
with os.fdopen(fd, "w") as f:
    json.dump({"url": f"http://{os.environ['HUB_IP']}:8765/mcp", "token": os.environ["HUB_TOKEN"]}, f, indent=2)
EOF
unset PG_PASSWORD HUB_TOKEN
say "wrote $MP/config.json and $MP/hub.json"

# 4. The pi extension comes from this repo via symlinks.sh — just check it's linked.
[[ -f "$EXT_DIR/mempalace.ts" ]] ||
  say "note: $EXT_DIR/mempalace.ts missing — run symlinks.sh (links ~/.dotfiles/pi/extensions there)"

# 5. Palace marker. A pgvector palace dir refuses READS (wake-up, status) until
#    its local marker exists, and mempalace only writes it on an upsert — so
#    re-upsert one existing drawer, unchanged, to create it.
if [[ ! -f "$MP/palace-shared/pgvector_backend.json" ]]; then
  "$HOME/.local/share/uv/tools/mempalace/bin/python" - <<'EOF' 2>/dev/null
from mempalace.config import MempalaceConfig
from mempalace.palace import get_collection
col = get_collection(MempalaceConfig().palace_path, create=True)
g = col.get(limit=1, include=["documents", "metadatas", "embeddings"])
if g["ids"]:
    col.upsert(ids=g["ids"], documents=g["documents"], metadatas=g["metadatas"],
               embeddings=[list(map(float, e)) for e in g["embeddings"]])
EOF
fi

# 6. Verify.
if mempalace status 2>&1 | grep -q "drawers"; then
  say "$(mempalace status 2>&1 | grep -m1 'MemPalace Status')"
else
  say "WARNING: 'mempalace status' couldn't read the shared palace — check Tailscale and $SPARK_HOST:5432"
fi
[[ -f "$HOME/.aws/credentials" ]] && grep -q '^\[personal\]' "$HOME/.aws/credentials" ||
  say "note: no 'personal' AWS profile yet — pi will use a cached/plain identity until it exists"
