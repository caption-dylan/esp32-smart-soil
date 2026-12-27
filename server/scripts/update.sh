#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
BRANCH="main"
PULL=1
args=()
worktree=""
cleanup() {
    local status=$?
    trap - EXIT
    if [[ -n "$worktree" && -d "$worktree" ]]; then
        git -C "$ROOT" worktree remove --force "$worktree" >/dev/null 2>&1 || {
            printf 'Warning: temporary worktree cleanup failed: %s\n' "$worktree" >&2
        }
    fi
    exit "$status"
}
fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'HELP'
Usage: bash server/scripts/update.sh [--no-pull] [deploy options] user@host

Deploy the latest origin/main in an isolated temporary Git worktree.
The current branch and all local uncommitted changes remain untouched.
All deployment options are forwarded to server/scripts/deploy.sh.

Options:
  --no-pull       Use the already-fetched origin/main without fetching.
  -h, --help      Show this help.

Examples:
  bash server/scripts/update.sh root@your-server
  bash server/scripts/update.sh -i ~/.ssh/id_ed25519 ubuntu@your-server
  bash server/scripts/update.sh --health-url http://127.0.0.1:8767/healthz root@your-server
HELP
}

while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-pull) PULL=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) args+=("$1"); shift ;;
    esac
done

command -v git >/dev/null 2>&1 || fail "git is required."
[[ -d "$ROOT/.git" || -f "$ROOT/.git" ]] || fail "Run this script from a Git checkout."
[[ ${#args[@]} -gt 0 ]] || { usage >&2; fail "Specify the SSH target, for example root@your-server."; }

if [[ "$PULL" == 1 ]]; then
    printf 'Fetching origin/%s...\n' "$BRANCH"
    git -C "$ROOT" fetch origin "$BRANCH"
fi

git -C "$ROOT" rev-parse --verify "refs/remotes/origin/$BRANCH" >/dev/null 2>&1 ||
    fail "origin/$BRANCH is unavailable. Fetch it first or check the remote configuration."

worktree="$(mktemp -d "${TMPDIR:-/tmp}/smart-soil-go-update.XXXXXXXX")"
rmdir "$worktree"
trap cleanup EXIT

printf 'Preparing isolated deployment worktree...\n'
git -C "$ROOT" worktree add --detach "$worktree" "origin/$BRANCH"

printf 'Deploying origin/%s at %s...\n' "$BRANCH" "$(git -C "$worktree" rev-parse --short HEAD)"
exec bash "$worktree/server/scripts/deploy.sh" "${args[@]}"
