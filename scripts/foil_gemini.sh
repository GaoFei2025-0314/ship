#!/usr/bin/env bash
set -euo pipefail

export PATH="$PATH:$HOME/.local/bin:/opt/homebrew/bin"

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_FILE="$SCRIPT_DIR/../models.conf"
if [[ -f "$CONF_FILE" ]]; then
  # shellcheck disable=SC1090
  source "$CONF_FILE"
fi

usage() {
  cat <<'EOF'
Usage:
  foil_gemini.sh plan <run_dir> [--repo <repo_dir>] [--family <gemini|claude>] [--model <agy_model>]
  foil_gemini.sh ux-review <run_dir> [--repo <repo_dir>] [--family <gemini|claude>] [--model <agy_model>]

Options:
  --family <gemini|claude>  Select fallback ladder from models.conf:
                            'gemini' (default, when main controller is Claude in agy)
                            'claude' (uses agy's built-in Claude Opus/Sonnet, NEVER claude CLI,
                                      for when main controller in agy is Gemini)
  --model <agy_model>       Explicit model slug tried first before falling back to ladder
EOF
}

if [[ $# -lt 2 ]] || [[ "${1:-}" == "-h" ]] || [[ "${1:-}" == "--help" ]]; then
  usage
  exit 0
fi

MODE="$1"
RUN_DIR_INPUT="$2"
shift 2

FAMILY="gemini"
EXPLICIT_MODEL="${SHIP_FOIL_MODEL:-}"
REPO_ROOT=""

while [[ $# -gt 0 ]]; do
  case "$1" in
    --family)
      FAMILY="${2:?Missing value for --family}"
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

if ! command -v agy >/dev/null 2>&1; then
  echo "[ERROR] 'agy' CLI not found in PATH ($PATH)." >&2
  exit 1
fi

RUN_DIR="$(cd "$RUN_DIR_INPUT" && pwd)"
mkdir -p "$RUN_DIR/logs"
EVENTS_LOG="$RUN_DIR/logs/model-events.log"

if [[ -z "$REPO_ROOT" ]]; then
  CANDIDATE_ROOT="$(cd "$RUN_DIR/../.." && pwd)"
  if git -C "$CANDIDATE_ROOT" rev-parse --show-toplevel >/dev/null 2>&1; then
    REPO_ROOT="$(git -C "$CANDIDATE_ROOT" rev-parse --show-toplevel)"
  else
    REPO_ROOT="$CANDIDATE_ROOT"
  fi
fi

cd "$REPO_ROOT"

if [[ "$FAMILY" == "claude" ]]; then
  BASE_CHAIN="${FOIL_CHAIN_CLAUDE:-agy:claude-opus-5-5-high agy:claude-sonnet-5-5-high agy:gemini-4-neon-xhigh}"
else
  BASE_CHAIN="${FOIL_CHAIN_DEFAULT:-agy:gemini-4-neon-xhigh agy:gemini-4-neon-high agy:gemini-4-carbon-high agy:gemini-4-hydrogen-xhigh}"
fi

CANDIDATES=()
if [[ -n "$EXPLICIT_MODEL" ]]; then
  CANDIDATES+=("agy:${EXPLICIT_MODEL#agy:}")
fi
for entry in $BASE_CHAIN; do
  if [[ ${#CANDIDATES[@]} -eq 0 ]] || [[ "${CANDIDATES[0]}" != "$entry" ]]; then
    CANDIDATES+=("$entry")
  fi
done

run_with_fallback() {
  local prompt="$1"
  local out_file="$2"
  local log_prefix="$3"
  local attempt=0

  for candidate in "${CANDIDATES[@]}"; do
    local model="${candidate#agy:}"
    attempt=$((attempt + 1))
    local err_log="$RUN_DIR/logs/${log_prefix}_${attempt}_${model}.err.log"
    rm -f "$out_file"

    if agy -p "$prompt" \
      --model "$model" \
      --mode plan \
      --disable-slash-commands \
      > "$out_file" 2> "$err_log" && [[ -s "$out_file" ]]; then
      if [[ "$attempt" -gt 1 ]]; then
        printf '[%s] [FALLBACK] foil(%s) succeeded on attempt %d with agy:%s\n' \
          "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$MODE" "$attempt" "$model" >> "$EVENTS_LOG"
        echo "[FALLBACK_OK] Output written to $out_file using fallback model agy:$model"
      else
        echo "[OK] Output written to $out_file (model: agy:$model)"
      fi
      return 0
    fi

    local reason
    reason="$(tail -n 3 "$err_log" 2>/dev/null | tr '\n' ' ' | cut -c1-160 || true)"
    printf '[%s] [WARN] foil(%s) candidate agy:%s failed: %s\n' \
      "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$MODE" "$model" "${reason:-empty output}" >> "$EVENTS_LOG"
    echo "[WARN] Model agy:$model unavailable or failed, trying next fallback..." >&2
  done

  echo "[ERROR] All foil model candidates failed: ${CANDIDATES[*]}" >&2
  return 1
}

case "$MODE" in
  plan)
    CONTEXT_FILE="$RUN_DIR/01-context.md"
    OUT_FILE="$RUN_DIR/02-plan-foil.md"

    if [[ ! -s "$CONTEXT_FILE" ]]; then
      echo "[ERROR] Missing or empty context pack: $CONTEXT_FILE" >&2
      exit 1
    fi

    PROMPT="$(cat <<EOF
你是一位独立架构师与产品技术专家，正在参与「双盲技术方案设计」。
你没有看过主控模型的任何方案，请完全独立思考，避免套话，直接给出最扎实、可落地的工程方案。
你可以按需只读查看当前仓库中的代码文件来核对细节，但不要修改任何文件。

请基于以下客观现状与需求背景，输出一份完整的独立方案（Markdown 格式）：
1. 核心设计思路与为什么这样选（明确指出你权衡过但放弃了什么替代方案）
2. 架构与数据流 / 接口设计（关键数据结构、接口边界、状态流转）
3. 前端交互与边界状态考量（加载、空态、错误恢复、文案关键点）
4. 风险点、兼容性与测试验收方案

=== 客观现状与需求背景 (01-context.md) ===
$(cat "$CONTEXT_FILE")
EOF
)"
    run_with_fallback "$PROMPT" "$OUT_FILE" "foil_plan"
    ;;

  ux-review)
    DESIGN_FILE="$RUN_DIR/03-design.md"
    SYNTHESIS_FILE="$RUN_DIR/02-synthesis.md"
    OUT_FILE="$RUN_DIR/03-ux-review.md"

    if [[ ! -s "$DESIGN_FILE" ]]; then
      echo "[ERROR] Missing or empty design draft: $DESIGN_FILE" >&2
      exit 1
    fi

    SYNTHESIS_BLOCK=""
    if [[ -s "$SYNTHESIS_FILE" ]]; then
      SYNTHESIS_BLOCK="$(cat <<EOF

=== 已拍板的方案背景 (02-synthesis.md) ===
$(cat "$SYNTHESIS_FILE")
EOF
)"
    fi

    PROMPT="$(cat <<EOF
你是一位苛刻但务实的产品交互设计师与 UX 文案审稿人。
请专门审查以下设计稿的「交互链路」与「用户可见文案」，不要发散无关需求，聚焦以下维度：
1. 交互死角：首屏/空数据态、加载中、弱网/报错重试、防重复点击、危险操作确认、返回/取消路径是否闭环？
2. 认知负担：层级是否啰嗦？有没有多余步骤可以直接砍掉？
3. 文案审校：按钮、提示语、报错信息是否讲人话、表意准确、术语前后一致？（发现问题请直接给出替换文案）

输出格式要求：
- 分为「必改项（阻塞体验或易引发误操作）」与「可选打磨项（文案润色与细节优化）」两部分，逐条简明列出问题与具体改法。
$SYNTHESIS_BLOCK

=== 待审设计稿 (03-design.md) ===
$(cat "$DESIGN_FILE")
EOF
)"
    run_with_fallback "$PROMPT" "$OUT_FILE" "foil_ux_review"
    ;;

  *)
    echo "[ERROR] Invalid mode '$MODE'. Expected 'plan' or 'ux-review'." >&2
    usage >&2
    exit 1
    ;;
esac
