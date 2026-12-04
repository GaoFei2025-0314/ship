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
CONF_FILE="$SCRIPT_DIR/../models.conf"
if [[ -f "$CONF_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$CONF_FILE"
fi

usage() {
  cat <<'EOF'
Usage:
  dispatch_backend.sh <run_dir> [--repo <repo_dir>] [--model <codex_model>]

Dispatches <run_dir>/04-work-order.md through the Codex fallback ladder in
models.conf (default: gpt-6.2-astra -> gpt-6.2-sol -> gpt-6-astra -> gpt-6.1-sol -> gpt-reserve).
If all Codex GPT models are unavailable/exhausted, exits with code 43 so the
Antigravity (agy) main controller can take over the work order seamlessly.
EOF
}

if [[ $# -lt 1 ]] || [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

RUN_DIR_INPUT="$1"
shift

EXPLICIT_MODEL="${SHIP_BACKEND_MODEL:-}"
REPO_ROOT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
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

WORK_ORDER="$RUN_DIR/04-work-order.md"
RECEIPT_FILE="$RUN_DIR/04-receipt.md"

if [[ ! -s "$WORK_ORDER" ]]; then
  echo "[ERROR] Missing or empty backend work order: $WORK_ORDER" >&2
  exit 1
fi

if ! command -v codex >/dev/null 2>&1; then
  printf '[%s] [CODEX_EXHAUSTED] codex CLI missing; hand off backend work order to agy.\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" >> "$EVENTS_LOG"
  echo "[CODEX_EXHAUSTED] 'codex' CLI not available. Main controller in agy should execute 04-work-order.md via subagent or directly." >&2
  exit 43
fi

if [[ -z "$REPO_ROOT" ]]; then
  CANDIDATE_ROOT="$(cd "$RUN_DIR/../.." && pwd)"
  if git -C "$CANDIDATE_ROOT" rev-parse --show-toplevel >/dev/null 2>&1; then
    REPO_ROOT="$(git -C "$CANDIDATE_ROOT" rev-parse --show-toplevel)"
  else
    REPO_ROOT="$CANDIDATE_ROOT"
  fi
fi

BASE_CHAIN="${BACKEND_CHAIN:-codex:gpt-6.2-astra codex:gpt-6.2-sol codex:gpt-6-astra codex:gpt-6.1-sol codex:gpt-reserve}"
CANDIDATES=()
if [[ -n "$EXPLICIT_MODEL" ]]; then
  CANDIDATES+=("codex:${EXPLICIT_MODEL#codex:}")
fi
for entry in $BASE_CHAIN; do
  if [[ ${#CANDIDATES[@]} -eq 0 ]] || [[ "${CANDIDATES[0]}" != "$entry" ]]; then
    CANDIDATES+=("$entry")
  fi
done

PROMPT="$(cat <<EOF
你是负责「写成块的后端」的高级后端工程师（Worker）。
主控架构师已经为你锁定了接口契约、写入文件边界与验收标准。请严格执行以下派活单：

硬性执行准则：
1. 严格遵守派活单中的「写入边界」——严禁修改任何被标记为禁止触碰的前端或无关文件，避免与主控并行开发产生冲突。
2. 若工作区已有前序中断留下的半成品后端改动，请先核对现状再继续补齐，保持幂等整洁。
3. 代码必须模块化、高内聚、无多余废话注释，完整覆盖正常路径与异常/错误码边界。
4. 编写并亲自运行派活单要求的单元测试 / 集成测试与类型检查，确保全部通过后再结束任务。
5. 你的最终回复将直接作为「回执」递交主控，请严格按派活单末尾的「回执格式要求」输出变更文件清单、契约对齐说明、实际运行的测试结果与联调提醒。

=== 后端派活单 (04-work-order.md) ===
$(cat "$WORK_ORDER")
EOF
)"

ATTEMPT=0
for candidate in "${CANDIDATES[@]}"; do
  MODEL="${candidate#codex:}"
  ATTEMPT=$((ATTEMPT + 1))
  LOG_FILE="$RUN_DIR/logs/dispatch_backend_${ATTEMPT}_${MODEL}.log"
  rm -f "$RECEIPT_FILE"

  if printf '%s\n' "$PROMPT" | codex exec \
    -m "$MODEL" \
    -s workspace-write \
    --approve-for-me \
    --ephemeral \
    -C "$REPO_ROOT" \
    -o "$RECEIPT_FILE" \
    - > "$LOG_FILE" 2>&1 && [[ -s "$RECEIPT_FILE" ]]; then
    if [[ "$ATTEMPT" -gt 1 ]]; then
      printf '[%s] [FALLBACK] backend dispatch succeeded on attempt %d with codex:%s\n' \
        "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$ATTEMPT" "$MODEL" >> "$EVENTS_LOG"
      echo "[FALLBACK_OK] Backend receipt written to $RECEIPT_FILE using fallback model codex:$MODEL"
    else
      echo "[OK] Backend receipt written to $RECEIPT_FILE (model: codex:$MODEL)"
    fi
    exit 0
  fi

  REASON="$(tail -n 5 "$LOG_FILE" 2>/dev/null | tr '\n' ' ' | cut -c1-180 || true)"
  printf '[%s] [WARN] backend candidate codex:%s failed: %s\n' \
    "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$MODEL" "${REASON:-empty receipt}" >> "$EVENTS_LOG"
  echo "[WARN] Backend model codex:$MODEL unavailable or failed, trying next GPT fallback..." >&2
done

printf '[%s] [CODEX_EXHAUSTED] All Codex backend models failed (%s); hand off to agy.\n' \
  "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "${CANDIDATES[*]}" >> "$EVENTS_LOG"
echo "[CODEX_EXHAUSTED] All Codex GPT models failed (${CANDIDATES[*]}). Main controller in agy should take over 04-work-order.md via invoke_subagent or direct execution." >&2
exit 43
