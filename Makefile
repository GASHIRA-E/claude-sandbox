# ============================================================
# Makefile — Claude Sandbox convenience commands
# ============================================================

.PHONY: build run shell logs list clean help

# Default: show help
help:
	@echo ""
	@echo "  Claude Sandbox — Makefile commands"
	@echo ""
	@echo "  make build              Build (or rebuild) the Docker image"
	@echo "  make shell              Open interactive bash shell in sandbox"
	@echo "  make list               List recent task logs"
	@echo "  make logs               Tail the most recent task log"
	@echo "  make clean              Remove stopped containers and dangling images"
	@echo ""
	@echo "  Run a task:"
	@echo "    ./run.sh \"your task\" [/path/to/project]"
	@echo "    ./run.sh --bg \"your task\" [/path/to/project]    # background"
	@echo ""

build:
	docker compose build

# Open a shell for debugging
shell:
	@bash run.sh --shell

# List recent tasks
list:
	@bash run.sh --list

# Tail most recent log
logs:
	@bash run.sh --logs

# Clean up Docker artifacts
clean:
	docker compose down --remove-orphans
	docker image prune -f
	@echo "✓ Cleaned up"
