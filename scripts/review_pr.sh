#!/usr/bin/env bash
set -euo pipefail

export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin"
if ! command -v codex >/dev/null 2>&1 && [[ -d "$HOME/.nvm/versions/node" ]]; then
  LATEST_NODE_BIN="$(ls -1d "$HOME/.nvm/versions/node/"*/bin 2>/dev/null | tail -n 1 || true)"
  if [[ -n "$LATEST_NODE_BIN" ]]; then
    export PATH="$LATEST_NODE_BIN:$PATH"
  fi
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
SCHEMA_FILE="$SCRIPT_DIR/../templates/review-schema.json"
CONF_FILE="$SCRIPT_DIR/../models.conf"
if [[ -f "$CONF_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$CONF_FILE"
fi

usage() {
  cat <<'EOF'
Usage:
  review_pr.sh <run_dir> [--base <base_branch>] [--repo <repo_dir>] [--model <[codex:|agy:]model>]

Runs code review in read-only mode with:
  1. Automatic fallback ladder from models.conf (Codex GPT-6.2 Sol -> GPT-6.1 Sol -> GPT-Reserve -> agy Gemini/Claude)
  2. Strict 2-round circuit breaker (exits 42 if 2 rounds already completed)
EOF
}

if [[ $# -lt 1 ]] || [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

RUN_DIR_INPUT="$1"
shift

EXPLICIT_MODEL="${SHIP_REVIEW_MODEL:-}"
BASE_BRANCH=""
REPO_ROOT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --base)
      BASE_BRANCH="${2:?Missing value for --base}"
      shift 2
      ;;
    --model)
      EXPLICIT_MODEL="${2:?Missing value for --model}"
      shift 2
      ;;
    --repo)
      REPO_ROOT="${2:?Missing value for --repo}"
      shift 2
      ;;
    *)
      echo "Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

RUN_DIR="$(cd "$RUN_DIR_INPUT" && pwd)"
mkdir -p "$RUN_DIR/logs"
EVENTS_LOG="$RUN_DIR/logs/model-events.log"

ROUND_FILE="$RUN_DIR/review-round.txt"
CURRENT_ROUND=0
if [[ -f "$ROUND_FILE" ]]; then
  CURRENT_ROUND="$(tr -d '[:space:]' < "$ROUND_FILE")"
fi

if [[ "$CURRENT_ROUND" -ge 2 ]]; then
  echo "[CIRCUIT_BREAKER] Code review has already completed the maximum 2 rounds ($RUN_DIR/05-review-r1.json, 05-review-r2.json). Do NOT run round 3." >&2
  exit 42
fi

if [[ -z "$REPO_ROOT" ]]; then
  CANDIDATE_ROOT="$(cd "$RUN_DIR/../.." && pwd)"
  REPO_ROOT="$(git -C "$CANDIDATE_ROOT" rev-parse --show-toplevel)"
fi

if [[ -z "$BASE_BRANCH" ]]; then
  if git -C "$REPO_ROOT" symbolic-ref refs/remotes/origin/HEAD >/dev/null 2>&1; then
    BASE_BRANCH="$(git -C "$REPO_ROOT" symbolic-ref --short refs/remotes/origin/HEAD | sed 's#^origin/##')"
  elif git -C "$REPO_ROOT" show-ref --verify --quiet refs/heads/main; then
    BASE_BRANCH="main"
  else
    BASE_BRANCH="master"
  fi
fi

NEXT_ROUND=$((CURRENT_ROUND + 1))
OUT_JSON="$RUN_DIR/05-review-r${NEXT_ROUND}.json"

ROUND_POLICY=""
PREV_REVIEW_BLOCK=""
if [[ "$NEXT_ROUND" -eq 1 ]]; then
  ROUND_POLICY="当前是第 1 轮审查（共最多 2 轮）。请全面检查是否存在真实缺陷（P0/P1）：逻辑 Bug、安全隐患、数据一致性风险、并发/空指针边界遗漏、偏离已拍板方案或接口契约、关键测试缺失。不要将主观代码风格偏好列为 blocking_issues。"
else
  ROUND_POLICY="当前是第 2 轮（最终轮）审查！请重点核实第 1 轮指出的 blocking_issues 是否已妥善修复、以及修复改动是否引入了新的 P0/P1 回归问题。严禁在第 2 轮临时追加与新改动无关的主观挑刺。"
  if [[ -s "$RUN_DIR/05-review-r1.json" ]]; then
    PREV_REVIEW_BLOCK="$(cat <<EOF

=== 第 1 轮审查记录 (05-review-r1.json) ===
$(cat "$RUN_DIR/05-review-r1.json")
EOF
)"
  fi
fi

CONTRACT_BLOCK=""
if [[ -s "$RUN_DIR/02-synthesis.md" ]]; then
  CONTRACT_BLOCK+=$'\n=== 已拍板方案 (02-synthesis.md) ===\n'"$(cat "$RUN_DIR/02-synthesis.md")"
fi
if [[ -s "$RUN_DIR/04-work-order.md" ]]; then
  CONTRACT_BLOCK+=$'\n\n=== 接口契约与验收标准 (04-work-order.md) ===\n'"$(cat "$RUN_DIR/04-work-order.md")"
fi

DIFF_STAT="$(git -C "$REPO_ROOT" diff --stat "${BASE_BRANCH}...HEAD" 2>/dev/null || git -C "$REPO_ROOT" diff --stat "$BASE_BRANCH" 2>/dev/null || true)"

PROMPT="$(cat <<EOF
你是异构代码审查守门员（Code Reviewer）。
$ROUND_POLICY

请在当前仓库只读运行 \`git diff ${BASE_BRANCH}...HEAD\`（必要时阅读关联上下文文件），对照以下方案与契约完成审查，并严格输出符合 JSON Schema 的纯 JSON 对象（字段：verdict, summary, blocking_issues, non_blocking_notes；如果没有实质 P0/P1 缺陷，verdict 必须为 "approve" 且 blocking_issues 为空数组）。

=== 变更文件概览 (${BASE_BRANCH}...HEAD) ===
$DIFF_STAT
$PREV_REVIEW_BLOCK
$CONTRACT_BLOCK
EOF
)"

BASE_CHAIN="${REVIEW_CHAIN:-codex:gpt-6.2-sol codex:gpt-6.1-sol codex:gpt-6-sol codex:gpt-reserve agy:gemini-4-neon-xhigh agy:claude-sonnet-5-5-high}"
CANDIDATES=()
if [[ -n "$EXPLICIT_MODEL" ]]; then
  if [[ "$EXPLICIT_MODEL" == *:* ]]; then
    CANDIDATES+=("$EXPLICIT_MODEL")
  else
    CANDIDATES+=("codex:$EXPLICIT_MODEL")
  fi
fi
for entry in $BASE_CHAIN; do
  if [[ ${#CANDIDATES[@]} -eq 0 ]] || [[ "${CANDIDATES[0]}" != "$entry" ]]; then
    CANDIDATES+=("$entry")
  fi
done

validate_review_json() {
  python3 - "$1" <<'PY' >/dev/null 2>&1
import json, sys
with open(sys.argv[1], "r", encoding="utf-8") as f:
    d = json.load(f)
assert d.get("verdict") in ("approve", "changes_requested")
assert isinstance(d.get("blocking_issues"), list)
assert isinstance(d.get("non_blocking_notes"), list)
PY
}

ATTEMPT=0
USED_CANDIDATE=""
for candidate in "${CANDIDATES[@]}"; do
  PROVIDER="${candidate%%:*}"
  MODEL="${candidate#*:}"
  ATTEMPT=$((ATTEMPT + 1))
  LOG_FILE="$RUN_DIR/logs/review_r${NEXT_ROUND}_${ATTEMPT}_${PROVIDER}_${MODEL}.log"
  rm -f "$OUT_JSON"

  if [[ "$PROVIDER" == "codex" ]]; then
    if ! command -v codex >/dev/null 2>&1; then
      echo "[WARN] 'codex' CLI missing, skipping $candidate..." >&2
      continue
    fi
    if printf '%s\n' "$PROMPT" | codex exec \
      -m "$MODEL" \
      -s read-only \
      --ephemeral \
      -C "$REPO_ROOT" \
      --output-schema "$SCHEMA_FILE" \
      -o "$OUT_JSON" \
      - > "$LOG_FILE" 2>&1 && [[ -s "$OUT_JSON" ]] && validate_review_json "$OUT_JSON"; then
      USED_CANDIDATE="$candidate"
      break
    fi
  elif [[ "$PROVIDER" == "agy" ]]; then
    if ! command -v agy >/dev/null 2>&1; then
      echo "[WARN] 'agy' CLI missing, skipping $candidate..." >&2
      continue
    fi
    if (cd "$REPO_ROOT" && agy -p "$PROMPT" \
      --model "$MODEL" \
      --mode plan \
      --json-schema "$SCHEMA_FILE" \
      --disable-slash-commands \
      > "$OUT_JSON" 2> "$LOG_FILE") && [[ -s "$OUT_JSON" ]] && validate_review_json "$OUT_JSON"; then
      USED_CANDIDATE="$candidate"
      break
    fi
  fi

  REASON="$(tail -n 4 "$LOG_FILE" 2>/dev/null | tr '\n' ' ' | cut -c1-160 || true)"
  printf '[%s] [WARN] review(r%d) candidate %s failed: %s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$NEXT_ROUND" "$candidate" "${REASON:-invalid/empty json}" >> "$EVENTS_LOG"
  echo "[WARN] Review model $candidate unavailable or failed, trying next fallback..." >&2
done

if [[ -z "$USED_CANDIDATE" ]]; then
  echo "[ERROR] All review candidates failed (${CANDIDATES[*]})." >&2
  exit 1
fi

if [[ "$ATTEMPT" -gt 1 ]]; then
  printf '[%s] [FALLBACK] review(r%d) succeeded on attempt %d with %s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$NEXT_ROUND" "$ATTEMPT" "$USED_CANDIDATE" >> "$EVENTS_LOG"
fi

printf '%s\n' "$NEXT_ROUND" > "$ROUND_FILE"

python3 - "$OUT_JSON" "$NEXT_ROUND" "$USED_CANDIDATE" "$ATTEMPT" <<'PY'
import json, sys
path, rnd, used, attempt = sys.argv[1], sys.argv[2], sys.argv[3], int(sys.argv[4])
with open(path, "r", encoding="utf-8") as f:
    data = json.load(f)
verdict = data.get("verdict", "unknown")
issues = data.get("blocking_issues", [])
tag = "[FALLBACK_OK]" if attempt > 1 else "[OK]"
print(f"{tag} Round {rnd}/2 review ({used}): verdict={verdict}, blocking_issues={len(issues)} -> {path}")
for idx, item in enumerate(issues, 1):
    print(f"  {idx}. [{item.get('severity')}] {item.get('file')}: {item.get('title')}")
PY
