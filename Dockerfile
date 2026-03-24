# ============================================================
# claude-sandbox — Docker image for Claude Code dangerous mode
# Git push is permanently blocked inside this container.
# No host credentials are ever mounted.
# ============================================================
FROM node:20-slim

LABEL maintainer="claude-sandbox"
LABEL description="Isolated Claude Code execution environment — git push blocked"

# ── System deps ──────────────────────────────────────────────
RUN apt-get update && apt-get install -y --no-install-recommends \
        git \
        curl \
        ca-certificates \
        bash \
        jq \
        ripgrep \
        procps \
    && rm -rf /var/lib/apt/lists/*

# ── Install Claude Code (global) ─────────────────────────────
RUN npm install -g @anthropic-ai/claude-code

# ── Create sandbox user (non-root, safer) ────────────────────
RUN groupadd -r sandbox && useradd -r -g sandbox -m -d /home/sandbox sandbox

# ── Git: global config that blocks push ──────────────────────
# Strategy 1: push remote rewrites to blocked endpoint
# Strategy 2: pre-push hook via global hooksPath (applied to ALL repos)
# Strategy 3: no credentials configured
COPY config/gitconfig /home/sandbox/.gitconfig
# Global hooks directory — applies to every repo without needing templateDir copy
RUN mkdir -p /etc/git-hooks-global
COPY git-hooks/pre-push /etc/git-hooks-global/pre-push
RUN chmod 755 /etc/git-hooks-global/pre-push \
    && chown sandbox:sandbox /home/sandbox/.gitconfig

# ── Runtime hook installer (for already-cloned repos) ────────
COPY scripts/install-hooks.sh /usr/local/bin/install-hooks
RUN chmod 755 /usr/local/bin/install-hooks

# ── Workspace mount point ─────────────────────────────────────
RUN mkdir -p /workspace && chown sandbox:sandbox /workspace

# ── Logs directory ───────────────────────────────────────────
RUN mkdir -p /logs && chown sandbox:sandbox /logs

# ── Claude Code settings ─────────────────────────────────────
COPY config/claude-settings.json /home/sandbox/.claude/settings.json
RUN chown -R sandbox:sandbox /home/sandbox/.claude

# ── Entrypoint ───────────────────────────────────────────────
COPY scripts/entrypoint.sh /usr/local/bin/entrypoint
RUN chmod 755 /usr/local/bin/entrypoint

USER sandbox
WORKDIR /workspace

# Prevent git from prompting for credentials
ENV GIT_TERMINAL_PROMPT=0
ENV GIT_SSH_COMMAND="echo 'SSH disabled in sandbox'; exit 1"
# Ensure Claude Code runs non-interactively
ENV CI=true

ENTRYPOINT ["/usr/local/bin/entrypoint"]
CMD ["--help"]
