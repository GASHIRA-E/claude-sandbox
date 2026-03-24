#!/usr/bin/env bash
# ============================================================
# extract-token.sh
# Claudeサブスクリプション（Pro/Max/Team/Enterprise）の認証トークンを
# 取り出して表示する。
#
# macOS: キーチェーン（"Claude Code-credentials"）から取得
# Linux: ~/.claude/.credentials.json から取得
#
# USAGE:
#   eval $(./scripts/extract-token.sh)       # 環境変数としてセット
#   ./scripts/extract-token.sh               # トークンを確認
# ============================================================
set -euo pipefail

extract_from_json() {
    local json="$1"
    echo "$json" | python3 -c "
import sys, json
d = json.load(sys.stdin)
token = (
    (d.get('claudeAiOauth') or {}).get('accessToken') or
    d.get('oauthToken') or
    d.get('accessToken')
)
if token:
    print(token)
" 2>/dev/null || echo ""
}

TOKEN=""

# ── macOS: キーチェーンから取得 ───────────────────────────
if [[ "$(uname)" == "Darwin" ]]; then
    raw=$(security find-generic-password -s "Claude Code-credentials" -w 2>/dev/null || echo "")
    if [[ -n "$raw" ]]; then
        TOKEN=$(extract_from_json "$raw")
    fi
fi

# ── Linux / フォールバック: ファイルから取得 ──────────────
if [[ -z "$TOKEN" ]]; then
    CREDS_FILE="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json"
    if [[ -f "$CREDS_FILE" ]]; then
        TOKEN=$(extract_from_json "$(cat "$CREDS_FILE")")
    fi
fi

# ── 取得失敗 ─────────────────────────────────────────────
if [[ -z "$TOKEN" ]]; then
    cat >&2 <<'EOF'
❌ 認証トークンが見つかりません。

ホストマシンで以下を実行してClaude Codeにログインしてください:
  claude login

ブラウザが開くので、Claudeアカウント（Pro/Max/Team/Enterprise）でログインしてください。

それでも解決しない場合は Claude Code を最新版に更新してください:
  npm update -g @anthropic-ai/claude-code
EOF
    exit 1
fi

# eval で使えるように export 形式で出力
echo "export ANTHROPIC_AUTH_TOKEN='${TOKEN}'"
echo "export ANTHROPIC_API_KEY=''"  # API keyより Auth tokenを優先させるため
