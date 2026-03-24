#!/usr/bin/env bash
# ============================================================
# run.sh — Submit a task to Claude Sandbox
#
# USAGE:
#   ./run.sh "your task description"
#   ./run.sh "your task" /path/to/project
#   ./run.sh --bg "your task" /path/to/project   # background
#   ./run.sh --list                               # list recent tasks
#   ./run.sh --logs [task-id]                     # view logs
# ============================================================
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_FILE="$SCRIPT_DIR/docker-compose.yml"
LOGS_DIR="$SCRIPT_DIR/logs"

# ── Helpers ──────────────────────────────────────────────────
DAEMON_NAME="claude-sandbox-daemon"

usage() {
    cat <<'EOF'
Usage:
  ./run.sh [OPTIONS] "task description" [/path/to/project]

─── 使い捨て実行（タスクごとにコンテナ起動・破棄）─────────────────
  ./run.sh "タスク内容"                          カレントディレクトリで実行
  ./run.sh "タスク内容" /path/to/project         プロジェクト指定
  ./run.sh --bg "タスク内容" /path/to/project    バックグラウンド実行

─── 常駐モード（コンテナを起動したままタスクを投げ込む）──────────────
  ./run.sh --daemon start /path/to/project       デーモン起動
  ./run.sh --daemon stop                         デーモン停止
  ./run.sh --daemon status                       状態確認
  ./run.sh --submit "タスク内容"                  タスク投入（デーモンへ）

─── 管理コマンド ──────────────────────────────────────────────────
  ./run.sh --list                                タスク履歴一覧
  ./run.sh --logs [task-id]                      ログ表示（省略時は最新）
  ./run.sh --shell [/path/to/project]            デバッグ用シェル
  ./run.sh --setup-subscription                  Proサブスクリプション認証
  ./run.sh --build                               Dockerイメージ再ビルド
EOF
    exit 0
}

check_env() {
    if [[ ! -f "$SCRIPT_DIR/.env" ]]; then
        echo "⚠️  .env file not found. Copying from .env.example..."
        cp "$SCRIPT_DIR/.env.example" "$SCRIPT_DIR/.env"
        echo ""
        echo "   認証方法を選んでください:"
        echo "   A) Claude Pro/Max/Team サブスクリプション（推奨・定額）:"
        echo "      ./run.sh --setup-subscription"
        echo ""
        echo "   B) APIキー（従量課金）:"
        echo "      .env に ANTHROPIC_API_KEY=sk-ant-api03-... を記入"
        exit 1
    fi
    # shellcheck disable=SC1091
    # PROJECT_DIR は CLI 引数が優先されるため、source 前後で保護する
    local _saved_project_dir="${PROJECT_DIR:-}"
    source "$SCRIPT_DIR/.env"
    if [[ -n "$_saved_project_dir" ]]; then
        PROJECT_DIR="$_saved_project_dir"
    fi

    # ANTHROPIC_AUTH_TOKEN（サブスクリプション）が優先
    if [[ -n "${ANTHROPIC_AUTH_TOKEN:-}" ]]; then
        AUTH_MODE="pro"
        return 0
    fi

    # フォールバック: API key
    if [[ -n "${ANTHROPIC_API_KEY:-}" ]]; then
        AUTH_MODE="apikey"
        return 0
    fi

    echo "❌ 認証情報が設定されていません。"
    echo ""
    echo "   A) Claudeサブスクリプション（Pro/Max/Team等）を使う場合:"
    echo "      ./run.sh --setup-subscription"
    echo ""
    echo "   B) APIキーを使う場合:"
    echo "      .env の ANTHROPIC_API_KEY に値を設定してください"
    exit 1
}

# Claudeサブスクリプション セットアップ
setup_subscription() {
    echo ""
    echo "🔐 Claudeサブスクリプション認証セットアップ"
    echo "════════════════════════════════════"

    # extract-token.sh でトークンを取得
    local token_output
    if ! token_output=$("$SCRIPT_DIR/scripts/extract-token.sh" 2>&1); then
        echo "$token_output" >&2
        echo ""
        echo "ホストで claude login を実行してから再試行してください。"
        exit 1
    fi

    # トークン値を取り出す
    local token
    token=$(echo "$token_output" | grep ANTHROPIC_AUTH_TOKEN | sed "s/export ANTHROPIC_AUTH_TOKEN='//;s/'//")

    if [[ -z "$token" ]]; then
        echo "❌ トークンの取り出しに失敗しました。"
        exit 1
    fi

    # .env を作成 / 更新
    if [[ ! -f "$SCRIPT_DIR/.env" ]]; then
        cp "$SCRIPT_DIR/.env.example" "$SCRIPT_DIR/.env"
    fi

    # 既存の値を置き換え
    if grep -q "^ANTHROPIC_AUTH_TOKEN=" "$SCRIPT_DIR/.env"; then
        sed -i.bak "s|^ANTHROPIC_AUTH_TOKEN=.*|ANTHROPIC_AUTH_TOKEN=${token}|" "$SCRIPT_DIR/.env"
    else
        echo "ANTHROPIC_AUTH_TOKEN=${token}" >> "$SCRIPT_DIR/.env"
    fi
    # API keyはクリア（Auth tokenが優先だが明示的に）
    sed -i.bak "s|^ANTHROPIC_API_KEY=.*|ANTHROPIC_API_KEY=|" "$SCRIPT_DIR/.env" 2>/dev/null || true
    rm -f "$SCRIPT_DIR/.env.bak"

    echo "✅ .env にトークンを書き込みました。"
    echo ""
    echo "⚠️  注意: .env はgitignoreされていますが、トークンを含む機密ファイルです。"
    echo "   他の人と共有しないでください。"
    echo ""
    echo "   トークンの有効期限が切れた場合は再度 ./run.sh --setup-subscription を実行してください。"
    exit 0
}

# ── Credentials helper ───────────────────────────────────────
# サブスクリプション認証用: ホストのキーチェーン（macOS）または
# ~/.claude/.credentials.json（Linux）から認証情報を一時ファイルに書き出す。
# コンテナへのファイルマウントで渡すことで OAuth フローが機能する。
write_credentials_file() {
    local dest="$1"
    if [[ "$(uname)" == "Darwin" ]]; then
        security find-generic-password -s "Claude Code-credentials" -w > "$dest" 2>/dev/null || true
    else
        local src="${CLAUDE_CONFIG_DIR:-$HOME/.claude}/.credentials.json"
        [[ -f "$src" ]] && cp "$src" "$dest" || true
    fi
    chmod 600 "$dest"
}

# ── Daemon mode ──────────────────────────────────────────────
daemon_start() {
    local project_dir="${1:-$(pwd)}"
    local abs_project
    abs_project="$(realpath "$project_dir")"

    if docker inspect "$DAEMON_NAME" &>/dev/null 2>&1; then
        local state
        state=$(docker inspect --format='{{.State.Status}}' "$DAEMON_NAME")
        if [[ "$state" == "running" ]]; then
            echo "⚠️  デーモンはすでに起動中です（プロジェクト: $abs_project）"
            echo "   停止するには: ./run.sh --daemon stop"
            exit 0
        else
            # 停止済みコンテナが残っている場合は削除
            docker rm "$DAEMON_NAME" &>/dev/null || true
        fi
    fi

    check_env
    mkdir -p "$LOGS_DIR"

    echo ""
    echo "🚀 デーモン起動中..."
    echo "   プロジェクト : $abs_project"
    echo "   コンテナ名   : $DAEMON_NAME"
    echo ""

    local auth_env=()
    # デーモン起動中は credentials ファイルを保持するため SCRIPT_DIR 直下に配置
    local daemon_creds="$SCRIPT_DIR/.daemon-credentials.json"
    if [[ "${AUTH_MODE:-}" == "pro" ]]; then
        write_credentials_file "$daemon_creds"
        auth_env+=(-v "${daemon_creds}:/home/sandbox/.claude/.credentials.json:ro")
        auth_env+=(-e "ANTHROPIC_AUTH_TOKEN=" -e "ANTHROPIC_API_KEY=")
    else
        rm -f "$daemon_creds"
        auth_env+=(-e "ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY}")
    fi

    docker run -d \
        --name "$DAEMON_NAME" \
        -v "${abs_project}:/workspace" \
        -v "${LOGS_DIR}:/logs" \
        -e GIT_TERMINAL_PROMPT=0 \
        -e "GIT_SSH_COMMAND=echo 'SSH disabled in sandbox'; exit 1" \
        -e CI=true \
        -e TASK_LOG_DIR=/logs \
        "${auth_env[@]}" \
        --entrypoint tail \
        claude-sandbox:latest \
        -f /dev/null > /dev/null

    echo "✅ デーモン起動完了"
    echo "   タスク投入 : ./run.sh --submit \"タスク内容\""
    echo "   停止       : ./run.sh --daemon stop"
}

daemon_stop() {
    if ! docker inspect "$DAEMON_NAME" &>/dev/null 2>&1; then
        echo "デーモンは起動していません。"
        exit 0
    fi
    echo "🛑 デーモンを停止中..."
    docker stop "$DAEMON_NAME" > /dev/null
    docker rm "$DAEMON_NAME" > /dev/null
    rm -f "$SCRIPT_DIR/.daemon-credentials.json"
    echo "✅ 停止しました。"
}

daemon_status() {
    if ! docker inspect "$DAEMON_NAME" &>/dev/null 2>&1; then
        echo "🔴 デーモン: 停止中"
        return
    fi
    local state
    state=$(docker inspect --format='{{.State.Status}}' "$DAEMON_NAME")
    local project
    project=$(docker inspect --format='{{range .Mounts}}{{if eq .Destination "/workspace"}}{{.Source}}{{end}}{{end}}' "$DAEMON_NAME")

    if [[ "$state" == "running" ]]; then
        echo "🟢 デーモン: 起動中"
    else
        echo "🟡 デーモン: $state"
    fi
    echo "   コンテナ名   : $DAEMON_NAME"
    echo "   プロジェクト : $project"

    # 実行中タスク数
    local running
    running=$(docker exec "$DAEMON_NAME" bash -c "pgrep -c node || echo 0" 2>/dev/null || echo "0")
    echo "   実行中タスク : ${running} プロセス"
}

# タスクをデーモンコンテナに投入する
submit_task() {
    local task="$1"

    if ! docker inspect "$DAEMON_NAME" &>/dev/null 2>&1 || \
       [[ "$(docker inspect --format='{{.State.Status}}' "$DAEMON_NAME")" != "running" ]]; then
        echo "❌ デーモンが起動していません。"
        echo "   起動するには: ./run.sh --daemon start /path/to/project"
        exit 1
    fi

    local task_id="task-$(date +%Y%m%d-%H%M%S)"
    local log_file="/logs/${task_id}.log"

    echo ""
    echo "📨 タスクを投入中..."
    echo "   Task ID : $task_id"
    echo "   Log     : $LOGS_DIR/${task_id}.log"
    echo ""

    # メタデータをコンテナ内に書き込む
    docker exec "$DAEMON_NAME" bash -c "
        jq -n \
            --arg id '$task_id' \
            --arg started \"\$(date -u +%Y-%m-%dT%H:%M:%SZ)\" \
            --arg task $(printf '%q' "$task") \
            '{task_id: \$id, started_at: \$started, task: \$task}' \
            > /logs/${task_id}.meta.json
    " 2>/dev/null || true

    # タスクをバックグラウンドで実行（nohupでデーモンプロセスから切り離す）
    docker exec -d "$DAEMON_NAME" bash -c "
        nohup /usr/local/bin/entrypoint $(printf '%q' "$task") \
            > $log_file 2>&1
    "

    echo "✅ 投入完了。ログを追跡中... (Ctrl+C で追跡終了、タスクは継続)"
    echo "──────────────────────────────────────────────────────────────"

    # ログファイルが作られるまで少し待つ
    local waited=0
    while [[ ! -f "$LOGS_DIR/${task_id}.log" ]] && [[ $waited -lt 10 ]]; do
        sleep 0.5
        waited=$((waited + 1))
    done

    if [[ -f "$LOGS_DIR/${task_id}.log" ]]; then
        tail -f "$LOGS_DIR/${task_id}.log"
    else
        echo "（ログファイルの作成を待っています... ./run.sh --logs で確認できます）"
    fi
}

list_tasks() {
    mkdir -p "$LOGS_DIR"
    local meta_files
    meta_files=$(ls -t "$LOGS_DIR"/*.meta.json 2>/dev/null || echo "")
    if [[ -z "$meta_files" ]]; then
        echo "No tasks found in $LOGS_DIR"
        return
    fi
    echo ""
    echo "Recent tasks:"
    echo "──────────────────────────────────────────────────────────────"
    printf "%-22s %-10s %-35s\n" "TASK ID" "STATUS" "TASK (preview)"
    echo "──────────────────────────────────────────────────────────────"
    while IFS= read -r f; do
        local tid started exit_code task_preview
        tid=$(jq -r '.task_id' "$f")
        started=$(jq -r '.started_at' "$f")
        exit_code=$(jq -r '.exit_code // "running"' "$f")
        task_preview=$(jq -r '.task' "$f" | head -c 35)
        local status_icon="🟡"
        [[ "$exit_code" == "0" ]] && status_icon="✅"
        [[ "$exit_code" =~ ^[1-9] ]] && status_icon="❌"
        printf "%s %-22s %-35s\n" "$status_icon" "$tid" "$task_preview..."
    done <<< "$meta_files"
    echo ""
}

show_logs() {
    local task_id="${1:-}"
    mkdir -p "$LOGS_DIR"
    local log_file
    if [[ -n "$task_id" ]]; then
        log_file="$LOGS_DIR/${task_id}.log"
    else
        log_file=$(ls -t "$LOGS_DIR"/*.log 2>/dev/null | head -1 || echo "")
    fi
    if [[ -z "$log_file" || ! -f "$log_file" ]]; then
        echo "No log file found."
        exit 1
    fi
    echo "📄 $log_file"
    echo "──────────────────────────────────────────────────────"
    cat "$log_file"
}

# ── Parse args ───────────────────────────────────────────────
BG_MODE=false
TASK=""
PROJECT_DIR=""

while [[ $# -gt 0 ]]; do
    case "$1" in
        --help|-h) usage ;;
        --setup-subscription)
            setup_subscription
            ;;
        --build)
            docker compose -f "$COMPOSE_FILE" build
            exit 0
            ;;
        --list)
            list_tasks
            exit 0
            ;;
        --logs)
            shift
            show_logs "${1:-}"
            exit 0
            ;;
        --shell)
            check_env
            PROJECT_DIR="${2:-$(pwd)}"
            echo "🐚 Opening interactive shell in sandbox..."
            echo "   Workspace: $PROJECT_DIR"
            docker compose -f "$COMPOSE_FILE" run --rm \
                -v "$(realpath "$PROJECT_DIR"):/workspace" \
                sandbox bash
            exit 0
            ;;
        --daemon)
            shift
            case "${1:-}" in
                start)
                    shift
                    check_env
                    daemon_start "${1:-$(pwd)}"
                    exit 0
                    ;;
                stop)
                    daemon_stop
                    exit 0
                    ;;
                status)
                    daemon_status
                    exit 0
                    ;;
                *)
                    echo "Usage: ./run.sh --daemon [start|stop|status]"
                    exit 1
                    ;;
            esac
            ;;
        --submit)
            shift
            if [[ -z "${1:-}" ]]; then
                echo "❌ タスク内容を指定してください。"
                exit 1
            fi
            submit_task "$1"
            exit 0
            ;;
        --bg) BG_MODE=true; shift ;;
        -*) echo "Unknown option: $1"; usage ;;
        *)
            if [[ -z "$TASK" ]]; then
                TASK="$1"
            else
                PROJECT_DIR="$1"
            fi
            shift
            ;;
    esac
done

# ── Validate ─────────────────────────────────────────────────
if [[ -z "$TASK" ]]; then
    echo "❌ No task specified."
    usage
fi

check_env

# Default project dir = current directory
if [[ -z "$PROJECT_DIR" ]]; then
    PROJECT_DIR="$(pwd)"
fi

if [[ ! -d "$PROJECT_DIR" ]]; then
    echo "❌ Project directory not found: $PROJECT_DIR"
    exit 1
fi

ABS_PROJECT="$(realpath "$PROJECT_DIR")"

echo ""
echo "🤖 Claude Sandbox"
echo "   Task    : $TASK"
echo "   Project : $ABS_PROJECT"
echo "   Mode    : $([ "$BG_MODE" = true ] && echo 'background' || echo 'foreground')"
echo ""

# ── Run ───────────────────────────────────────────────────────
mkdir -p "$LOGS_DIR"

AUTH_ARGS=()
if [[ "${AUTH_MODE:-}" == "pro" ]]; then
    TEMP_CREDS=$(mktemp /tmp/claude-creds-XXXXXX.json)
    write_credentials_file "$TEMP_CREDS"
    AUTH_ARGS+=(-v "${TEMP_CREDS}:/home/sandbox/.claude/.credentials.json:ro")
    AUTH_ARGS+=(-e "ANTHROPIC_AUTH_TOKEN=" -e "ANTHROPIC_API_KEY=")
    trap "rm -f '${TEMP_CREDS}'" EXIT
    echo "   Auth    : Claudeサブスクリプション"
else
    AUTH_ARGS+=(-e "ANTHROPIC_API_KEY=${ANTHROPIC_API_KEY}")
    echo "   Auth    : APIキー"
fi

DOCKER_RUN_ARGS=(
    compose -f "$COMPOSE_FILE" run --rm
    -v "${ABS_PROJECT}:/workspace"
    -v "${LOGS_DIR}:/logs"
    "${AUTH_ARGS[@]}"
    sandbox
    "$TASK"
)

if [[ "$BG_MODE" == true ]]; then
    # Background: detach, then tail the newest log
    docker "${DOCKER_RUN_ARGS[@]}" &
    BG_PID=$!
    echo "🚀 Task started in background (PID: $BG_PID)"
    echo ""
    # Wait briefly for the log file to be created, then tail it
    sleep 2
    LATEST_LOG=$(ls -t "$LOGS_DIR"/*.log 2>/dev/null | head -1 || echo "")
    if [[ -n "$LATEST_LOG" ]]; then
        echo "📄 Following log: $LATEST_LOG"
        echo "   (Ctrl+C to stop following — task continues in background)"
        echo "──────────────────────────────────────────────────────────────"
        tail -f "$LATEST_LOG" &
        TAIL_PID=$!
        # Stop tailing when background process ends
        wait $BG_PID 2>/dev/null || true
        kill $TAIL_PID 2>/dev/null || true
        echo ""
        echo "✅ Task finished. Log: $LATEST_LOG"
    else
        echo "Waiting for task to complete (PID: $BG_PID)..."
        wait $BG_PID
    fi
else
    # Foreground
    docker "${DOCKER_RUN_ARGS[@]}"
fi
