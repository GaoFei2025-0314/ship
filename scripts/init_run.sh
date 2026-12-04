#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: init_run.sh <feature-slug> [--repo <repo_dir>]

Initializes <repo>/.ship/<slug>/ state directory and adds .ship/ to
.git/info/exclude so workflow artifacts never dirty git status.
EOF
}

if [[ $# -lt 1 ]] || [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

RAW_SLUG="$1"
shift

REPO_ARG=""
while [[ $# -gt 0 ]]; do
  case "$1" in
    --repo)
      REPO_ARG="${2:?Missing value for --repo}"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

# Sanitize slug: keep ASCII/Unicode safe path characters, replace spaces/slashes with hyphens
SLUG="$(printf '%s' "$RAW_SLUG" | tr '[:upper:]' '[:lower:]' | sed -E 's#[[:space:]/\\:]+#-#g; s#^-+##; s#-+$##')"
if [[ -z "$SLUG" ]]; then
  SLUG="run-$(date +%Y%m%d-%H%M%S)"
fi

if [[ -n "$REPO_ARG" ]]; then
  cd "$REPO_ARG"
fi

if git rev-parse --show-toplevel >/dev/null 2>&1; then
  REPO_ROOT="$(git rev-parse --show-toplevel)"
  EXCLUDE_FILE="$(git -C "$REPO_ROOT" rev-parse --git-path info/exclude)"
  mkdir -p "$(dirname "$EXCLUDE_FILE")"
  touch "$EXCLUDE_FILE"
  if ! grep -qxF '.ship/' "$EXCLUDE_FILE" 2>/dev/null; then
    printf '\n# Local artifacts for ship multi-model workflow\n.ship/\n' >> "$EXCLUDE_FILE"
  fi
else
  REPO_ROOT="$(pwd)"
fi

RUN_DIR="$REPO_ROOT/.ship/$SLUG"
mkdir -p "$RUN_DIR/logs"

if [[ ! -f "$RUN_DIR/review-round.txt" ]]; then
  printf '0\n' > "$RUN_DIR/review-round.txt"
fi

printf 'REPO_ROOT=%s\nRUN_DIR=%s\nSLUG=%s\n' "$REPO_ROOT" "$RUN_DIR" "$SLUG"
