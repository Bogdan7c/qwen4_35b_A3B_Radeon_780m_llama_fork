#!/usr/bin/env bash
set -euo pipefail

# Builds the hardware-tuned Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-Turbo model
# (21.72 GiB Shard 1 + high-precision PLE Shard 2) with zero MoE double-quantization:
#   - All 40 MoE layers (ffn_*_exps): 100% untouched single-pass BF16-imatrix AD-Q4_K_M
#   - All Hyper-Connections (hc_*):   100% untouched Q8_0
#   - Dense non-HC layers:            imatrix-quantized Q4_K / Q5_K / F16
#   - Draft-only MTP layer (blk.40):  Q5_K (zero target quality impact)

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
BIN_DIR="${ROOT_DIR}/llama.cpp/build/bin"
MODELS_DIR="${ROOT_DIR}/models"
CALIB_FILE="${ROOT_DIR}/scripts/calib_corpus.txt"

HF_BASE="https://huggingface.co/AtomicChat/Qwen4-35B-A3B-Uncensored-GGUF/resolve/main"
# PLE_TIER=Q5_K_M (14.31 GiB, higher PLE precision, default) or Q4_K_M (13.11 GiB)
PLE_TIER="${PLE_TIER:-Q5_K_M}"
KEEP_RAW_Q4="${KEEP_RAW_Q4:-0}"
SKIP_MMPROJ="${SKIP_MMPROJ:-0}"
THREADS="${THREADS:-$(nproc)}"

RAW_DIR="${MODELS_DIR}/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M"
PLE_DIR="${MODELS_DIR}/Qwen4-35B-A3B-Uncensored-AD-${PLE_TIER}"
OUT_DIR="${MODELS_DIR}/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-Turbo"
IMATRIX_FILE="${MODELS_DIR}/qwen4_imatrix.gguf"
MMPROJ_FILE="${MODELS_DIR}/mmproj-Qwen4-35B-A3B-F16.gguf"

RAW_S1="${RAW_DIR}/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-00001-of-00002.gguf"
RAW_S2="${RAW_DIR}/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-00002-of-00002.gguf"
PLE_S2="${PLE_DIR}/Qwen4-35B-A3B-Uncensored-AD-${PLE_TIER}-00002-of-00002.gguf"
OUT_PREFIX="${OUT_DIR}/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-Turbo.gguf"
OUT_S1="${OUT_DIR}/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-Turbo-00001-of-00002.gguf"
OUT_S2="${OUT_DIR}/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-Turbo-00002-of-00002.gguf"

for bin in llama-imatrix llama-quantize; do
  if [[ ! -x "${BIN_DIR}/${bin}" ]]; then
    echo "ERROR: ${BIN_DIR}/${bin} not found. Run ./scripts/setup-llama.sh first." >&2
    exit 1
  fi
done

mkdir -p "${RAW_DIR}" "${PLE_DIR}" "${OUT_DIR}"

# 1. Download Shard 2 (PLE embedding table)
if [[ ! -f "${PLE_S2}" ]]; then
  echo "==> Downloading PLE Shard 2 (AD-${PLE_TIER})..."
  curl -fL -C - "${HF_BASE}/Qwen4-35B-A3B-Uncensored-AD-${PLE_TIER}-00002-of-00002.gguf" -o "${PLE_S2}"
else
  echo "==> Reusing existing PLE Shard 2: ${PLE_S2}"
fi

# 2. Download single-pass BF16-imatrix AD-Q4_K_M Shard 1 (22.81 GiB)
if [[ ! -f "${RAW_S1}" ]]; then
  echo "==> Downloading AD-Q4_K_M Shard 1 (22.81 GiB)..."
  curl -fL -C - "${HF_BASE}/Qwen4-35B-A3B-Uncensored-AD-Q4_K_M-00001-of-00002.gguf" -o "${RAW_S1}"
else
  echo "==> Reusing existing AD-Q4_K_M Shard 1: ${RAW_S1}"
fi

ln -sf "../Qwen4-35B-A3B-Uncensored-AD-${PLE_TIER}/Qwen4-35B-A3B-Uncensored-AD-${PLE_TIER}-00002-of-00002.gguf" "${RAW_S2}"

# 3. Compute importance matrix for dense surgical pass (~2 min on Radeon 780M)
if [[ ! -f "${IMATRIX_FILE}" ]]; then
  echo "==> Computing importance matrix (32 chunks on calib_corpus.txt)..."
  "${BIN_DIR}/llama-imatrix" \
    -m "${RAW_S1}" \
    -f "${CALIB_FILE}" \
    -o "${IMATRIX_FILE}" \
    -c 512 --chunks 32 -b 512 -ub 512 \
    -ngl 99 -fa on -ctk q8_0 -ctv q8_0 \
    -lzm on -t 8
else
  echo "==> Reusing existing imatrix: ${IMATRIX_FILE}"
fi

# 4. Run surgical COPY quantization (only touches dense non-HC tensors + draft blk.40)
echo "==> Building AD-Q4_K_M-Turbo Shard 1 (~30s)..."
LLAMA_QUANT_ONLY_SPLIT0=1 "${BIN_DIR}/llama-quantize" \
  --allow-requantize --keep-split \
  --imatrix "${IMATRIX_FILE}" \
  --tensor-type 'blk\.([0-9]|[123][0-9])\.attn_qkv_gate\.weight=q4_k' \
  --tensor-type 'blk\.([0-9]|[123][0-9])\.ssm_out\.weight=q5_k' \
  --tensor-type 'blk\.([0-9]|[123][0-9])\.attn_(q|output)\.weight=q5_k' \
  --tensor-type 'blk\.([0-9]|[123][0-9])\.ffn_(gate|up|down)_shexp\.weight=q4_k' \
  --tensor-type 'blk\.([0-9]|[123][0-9])\.ffn_gate_inp\.weight=f16' \
  --tensor-type 'blk\.40\..*exps\.weight=q5_k' \
  --tensor-type 'blk\.40\.(nextn\.eh_proj|attn_(q|output)|ffn_.*shexp)\.weight=q5_k' \
  --output-tensor-type q5_k \
  "${RAW_S1}" \
  "${OUT_PREFIX}" \
  COPY "${THREADS}"

ln -sf "../Qwen4-35B-A3B-Uncensored-AD-${PLE_TIER}/Qwen4-35B-A3B-Uncensored-AD-${PLE_TIER}-00002-of-00002.gguf" "${OUT_S2}"

# 5. Download FP16 vision projector (native FP16 on RDNA 3 Radeon 780M)
if [[ "${SKIP_MMPROJ}" != "1" ]]; then
  if [[ ! -f "${MMPROJ_FILE}" ]]; then
    echo "==> Downloading FP16 vision projector (0.84 GiB)..."
    curl -fL -C - "${HF_BASE}/mmproj-Qwen4-35B-A3B-F16.gguf" -o "${MMPROJ_FILE}"
  else
    echo "==> Reusing existing vision projector: ${MMPROJ_FILE}"
  fi
fi

# 6. Clean up intermediate raw Shard 1 & imatrix unless KEEP_RAW_Q4=1
if [[ "${KEEP_RAW_Q4}" != "1" ]]; then
  echo "==> Removing intermediate raw AD-Q4_K_M Shard 1 & imatrix (set KEEP_RAW_Q4=1 to retain)..."
  rm -f "${IMATRIX_FILE}"
  if [[ "${PLE_TIER}" != "Q4_K_M" ]]; then
    rm -rf "${RAW_DIR}"
  else
    rm -f "${RAW_S1}"
  fi
fi

echo "==> Ready! Final model:"
ls -lh "${OUT_S1}" "${OUT_S2}"
[[ -f "${MMPROJ_FILE}" ]] && ls -lh "${MMPROJ_FILE}"
echo "Launch with: ./start-server.sh"
