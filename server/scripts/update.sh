#!/usr/bin/env bash
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/../.." && pwd)"
DEPLOY="$ROOT/server/scripts/deploy.sh"
BRANCH="main"
PULL=1

fail() { printf 'Error: %s\n' "$*" >&2; exit 1; }

usage() {
    cat <<'HELP'
Usage: bash server/scripts/update.sh [--no-pull] [deploy options] user@host

Update the local main branch, then cross-compile and deploy the Go service.
All deployment options are forwarded to server/scripts/deploy.sh.

Options:
  --no-pull       Skip git fetch/pull; deploy the current local checkout.
  -h, --help      Show this help.

Examples:
  bash server/scripts/update.sh root@your-server
  bash server/scripts/update.sh -i ~/.ssh/id_ed25519 ubuntu@your-server
  bash server/scripts/update.sh --health-url http://127.0.0.1:8767/healthz root@your-server
  bash server/scripts/update.sh --no-pull root@your-server
HELP
}

args=()
while [[ $# -gt 0 ]]; do
    case "$1" in
        --no-pull) PULL=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) args+=("$1"); shift ;;
    esac
done

[[ -x "$DEPLOY" || -f "$DEPLOY" ]] || fail "Deployment script not found: $DEPLOY"
command -v git >/dev/null 2>&1 || fail "git is required."
[[ -d "$ROOT/.git" ]] || fail "Run this script from a Git checkout."

if [[ "$PULL" == 1 ]]; then
    branch="$(git -C "$ROOT" branch --show-current)"
    [[ "$branch" == "$BRANCH" ]] || fail "Current branch is '$branch'; switch to '$BRANCH' before updating."

    if [[ -n "$(git -C "$ROOT" status --porcelain)" ]]; then
        fail "Working tree is not clean. Commit/stash local changes, or use --no-pull to deploy the current checkout."
    fi

    printf 'Fetching origin/%s...\n' "$BRANCH"
    git -C "$ROOT" fetch origin "$BRANCH"
    git -C "$ROOT" pull --ff-only origin "$BRANCH"
fi

[[ ${#args[@]} -gt 0 ]] || { usage >&2; fail "Specify the SSH target, for example root@your-server."; }

printf '\nDeploying Go service from %s...\n' "$(git -C "$ROOT" rev-parse --short HEAD)"
exec bash "$DEPLOY" "${args[@]}"
