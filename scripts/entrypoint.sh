#!/usr/bin/env bash
# ============================================================
# entrypoint.sh — Claude Sandbox container entrypoint
#
# Usage (inside container, called by docker-compose / docker run):
#   entrypoint "your task description here"
#   entrypoint --help
# ============================================================
set -euo pipefail

TASK_LOG_DIR="${TASK_LOG_DIR:-/logs}"
WORKSPACE="${WORKSPACE:-/workspace}"

# ── Install push-blocking hooks into the current workspace ───
install_hooks() {
    local repo_root
    repo_root=$(git -C "$WORKSPACE" rev-parse --show-toplevel 2>/dev/null || echo "")
    if [[ -n "$repo_root" ]]; then
        local hooks_dir="$repo_root/.git/hooks"
        mkdir -p "$hooks_dir"
        cat > "$hooks_dir/pre-push" <<'HOOK'
#!/usr/bin/env bash
cat >&2 <<'EOF'
╔══════════════════════════════════════════════════════════════╗
║  🔒  PUSH BLOCKED — claude-sandbox security policy           ║
║  Push is disabled inside the sandbox. Use host to push.      ║
╚══════════════════════════════════════════════════════════════╝
EOF
exit 1
HOOK
        chmod +x "$hooks_dir/pre-push"
        echo "[sandbox] ✓ push-block hook installed in $repo_root"
    fi
}

# ── Help ─────────────────────────────────────────────────────
if [[ "${1:-}" == "--help" || "${1:-}" == "-h" ]]; then
    cat <<'EOF'
╔══════════════════════════════════════════════════════════════════╗
║              Claude Sandbox — Dangerous Mode Runner              ║
╠══════════════════════════════════════════════════════════════════╣
║                                                                  ║
║  USAGE                                                           ║
║    docker compose run --rm sandbox "your task"                   ║
║    ./run.sh "your task" [/path/to/project]                       ║
║                                                                  ║
║  ENVIRONMENT                                                     ║
║    ANTHROPIC_AUTH_TOKEN  subscription token (Pro/Max/Team)       ║
║    ANTHROPIC_API_KEY     API key (pay-as-you-go)                 ║
║    (either one is required)                                      ║
║    TASK_LOG_DIR        log output directory (default: /logs)     ║
║    WORKSPACE           project directory   (default: /workspace) ║
║                                                                  ║
║  SECURITY                                                        ║
║    • git push is blocked via pre-push hook + URL rewrite         ║
║    • No SSH keys or git credentials are available                ║
║    • GIT_TERMINAL_PROMPT=0 (no interactive prompts)              ║
║    • All changes are local to the mounted volume only            ║
║                                                                  ║
╚══════════════════════════════════════════════════════════════════╝
EOF
    exit 0
fi

# ── Validate ─────────────────────────────────────────────────
CREDS_FILE="/home/sandbox/.claude/.credentials.json"
if [[ -z "${ANTHROPIC_AUTH_TOKEN:-}" ]] && \
   [[ -z "${ANTHROPIC_API_KEY:-}" ]] && \
   [[ ! -f "$CREDS_FILE" ]]; then
    echo "[sandbox] ERROR: No authentication credentials set." >&2
    echo "  Option A (subscription): ./run.sh --setup-subscription" >&2
    echo "  Option B (API key):      set ANTHROPIC_API_KEY in .env" >&2
    exit 1
fi

if [[ $# -lt 1 ]]; then
    echo "[sandbox] ERROR: No task provided." >&2
    echo "  Usage: entrypoint \"describe what Claude should do\"" >&2
    exit 1
fi

TASK="$*"

# ── Setup ─────────────────────────────────────────────────────
install_hooks

# Generate a task ID based on timestamp
TASK_ID="task-$(date +%Y%m%d-%H%M%S)"
LOG_FILE="$TASK_LOG_DIR/${TASK_ID}.log"
mkdir -p "$TASK_LOG_DIR"

echo "[sandbox] ════════════════════════════════════════════"
echo "[sandbox]  Task ID : $TASK_ID"
echo "[sandbox]  Log     : $LOG_FILE"
echo "[sandbox]  Working : $WORKSPACE"
echo "[sandbox] ════════════════════════════════════════════"
echo "[sandbox]  Task:"
echo "$TASK" | sed 's/^/[sandbox]    /'
echo "[sandbox] ════════════════════════════════════════════"

# ── Write task metadata ───────────────────────────────────────
cat > "$TASK_LOG_DIR/${TASK_ID}.meta.json" <<METAJSON
{
  "task_id": "$TASK_ID",
  "started_at": "$(date -u +%Y-%m-%dT%H:%M:%SZ)",
  "workspace": "$WORKSPACE",
  "task": $(echo "$TASK" | jq -Rs .)
}
METAJSON

# ── Run Claude Code in dangerous mode ────────────────────────
echo "[sandbox] Starting Claude Code (--dangerously-skip-permissions)..."
echo ""

cd "$WORKSPACE"

# Tee output to both terminal and log file
claude \
    --dangerously-skip-permissions \
    --print \
    "$TASK" \
    2>&1 | tee "$LOG_FILE"

EXIT_CODE=${PIPESTATUS[0]}

# ── Finalize ─────────────────────────────────────────────────
FINISHED_AT="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
echo ""
echo "[sandbox] ════════════════════════════════════════════"
echo "[sandbox]  Finished : $FINISHED_AT"
echo "[sandbox]  Exit     : $EXIT_CODE"
echo "[sandbox]  Log      : $LOG_FILE"
echo "[sandbox] ════════════════════════════════════════════"

# Update metadata with completion info
jq --arg finished "$FINISHED_AT" \
   --argjson exit_code "$EXIT_CODE" \
   '. + {finished_at: $finished, exit_code: $exit_code}' \
   "$TASK_LOG_DIR/${TASK_ID}.meta.json" > /tmp/meta.tmp \
   && mv /tmp/meta.tmp "$TASK_LOG_DIR/${TASK_ID}.meta.json"

exit "$EXIT_CODE"
