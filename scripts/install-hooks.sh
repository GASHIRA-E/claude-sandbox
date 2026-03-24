#!/usr/bin/env bash
# ============================================================
# install-hooks.sh
# Installs push-blocking git hooks into a repo that was
# already cloned before being mounted into the sandbox.
#
# Run this manually if your repo's .git/hooks/pre-push
# was not created by the global template.
# ============================================================
set -euo pipefail

TARGET="${1:-$(pwd)}"

if ! git -C "$TARGET" rev-parse --git-dir &>/dev/null; then
    echo "Error: $TARGET is not a git repository."
    exit 1
fi

GIT_DIR=$(git -C "$TARGET" rev-parse --git-dir)
HOOKS_DIR="$GIT_DIR/hooks"
mkdir -p "$HOOKS_DIR"

cat > "$HOOKS_DIR/pre-push" <<'EOF'
#!/usr/bin/env bash
cat >&2 <<'MSG'
╔══════════════════════════════════════════════════════════════╗
║  🔒  PUSH BLOCKED — claude-sandbox security policy           ║
║  Push is disabled inside the sandbox. Use host to push.      ║
╚══════════════════════════════════════════════════════════════╝
MSG
exit 1
EOF
chmod +x "$HOOKS_DIR/pre-push"

echo "✓ pre-push hook installed at $HOOKS_DIR/pre-push"
