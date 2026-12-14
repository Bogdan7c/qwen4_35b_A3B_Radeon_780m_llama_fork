#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
LLAMA_SERVER="$(readlink -f "${SCRIPT_DIR}/llama.cpp/build/bin/llama-server" 2>/dev/null || echo "${SCRIPT_DIR}/llama.cpp/build/bin/llama-server")"
TIMEOUT="${STOP_TIMEOUT:-10}"

find_pids() {
  local all_pids repo_pids="" pid exe
  all_pids="$(pgrep -x llama-server 2>/dev/null || true)"
  [[ -z "${all_pids}" ]] && return 0

  # Prefer exact binary from this repo, fall back to any llama-server process
  for pid in ${all_pids}; do
    exe="$(readlink -f "/proc/${pid}/exe" 2>/dev/null || true)"
    if [[ "${exe}" == "${LLAMA_SERVER}" || "${exe}" == "${LLAMA_SERVER} (deleted)" ]]; then
      repo_pids+="${pid} "
    fi
  done

  if [[ -n "${repo_pids}" ]]; then
    echo "${repo_pids% }"
  else
    echo "${all_pids}" | tr '\n' ' ' | sed 's/ $//'
  fi
}

filter_alive() {
  local alive="" pid
  for pid in $*; do
    if kill -0 "${pid}" 2>/dev/null; then
      alive+="${pid} "
    fi
  done
  echo "${alive% }"
}

get_gtt_line() {
  local gtt_used="" gtt_total="" used_gib total_gib
  for f in /sys/class/drm/card*/device/mem_info_gtt_used; do
    if [[ -r "${f}" ]]; then
      gtt_used="${f}"
      gtt_total="${f%mem_info_gtt_used}mem_info_gtt_total"
      break
    fi
  done
  if [[ -n "${gtt_used}" ]]; then
    used_gib="$(awk '{printf "%.2f", $1/1024/1024/1024}' "${gtt_used}")"
    if [[ -r "${gtt_total}" ]]; then
      total_gib="$(awk '{printf "%.2f", $1/1024/1024/1024}' "${gtt_total}")"
      echo "GPU GTT used: ${used_gib} / ${total_gib} GiB"
    else
      echo "GPU GTT used: ${used_gib} GiB"
    fi
  fi
}

print_mem_status() {
  local gtt_line
  gtt_line="$(get_gtt_line)"
  if [[ -n "${gtt_line}" ]]; then
    echo "${gtt_line}"
  fi
  free -h | awk 'NR==1 || NR==2 {print}'
}

PIDS="$(find_pids)"
if [[ -z "${PIDS}" ]]; then
  echo "llama-server is not running."
  print_mem_status
  exit 0
fi

GTT_BEFORE="$(get_gtt_line)"
echo "Stopping llama-server (PID: ${PIDS}) and unloading model from GTT/RAM..."
if [[ -n "${GTT_BEFORE}" ]]; then
  echo "Before: ${GTT_BEFORE}"
fi
# Graceful SIGTERM lets Vulkan release GTT allocations cleanly
kill -TERM ${PIDS} 2>/dev/null || true

ticks=0
max_ticks=$((TIMEOUT * 2))
while [[ ${ticks} -lt ${max_ticks} ]]; do
  ALIVE="$(filter_alive ${PIDS})"
  if [[ -z "${ALIVE}" ]]; then
    break
  fi
  sleep 0.5
  ticks=$((ticks + 1))
done

ALIVE="$(filter_alive ${PIDS})"
if [[ -n "${ALIVE}" ]]; then
  echo "Process still alive after ${TIMEOUT}s, forcing SIGKILL (PID: ${ALIVE})..."
  kill -KILL ${ALIVE} 2>/dev/null || true
  sleep 1
fi

ALIVE="$(filter_alive ${PIDS})"
if [[ -n "${ALIVE}" ]]; then
  echo "ERROR: failed to stop llama-server (PID: ${ALIVE})." >&2
  exit 1
fi

# Brief pause so amdgpu GTT counters settle
sleep 0.5
echo "llama-server stopped; model unloaded."
print_mem_status
