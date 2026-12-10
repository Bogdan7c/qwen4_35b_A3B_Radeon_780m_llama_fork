#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LLAMA_CLI="${SCRIPT_DIR}/llama.cpp/build/bin/llama-cli"
MODEL="${MODEL:-${SCRIPT_DIR}/models/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-Turbo/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-Turbo-00001-of-00002.gguf}"

export GGML_VK_MAX_NODES_PER_SUBMIT="${GGML_VK_MAX_NODES_PER_SUBMIT:-10000}"
export QWEN4_MTP_HEAD="${QWEN4_MTP_HEAD:-q5_k:104000}"

exec "${LLAMA_CLI}" \
  -m "${MODEL}" \
  -c 1048576 \
  -ngl 99 \
  -fa on \
  -ctk q8_0 \
  -ctv q8_0 \
  -ctkd q4_0 \
  -ctvd q4_0 \
  -b 2048 \
  -ub 256 \
  --spec-draft-n-ubatch 128 \
  -t 8 \
  --lazy-mode on \
  -fit off \
  --jinja \
  --spec-type ngram-mod,draft-mtp \
  --spec-draft-sampling probabilistic \
  --spec-draft-n-max 2 \
  --temp 0.35 \
  --top-k 20 \
  --top-p 0.9 \
  --min-p 0 \
  --repeat-penalty 1 \
  "$@"
