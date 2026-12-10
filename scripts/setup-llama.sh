#!/usr/bin/env bash
set -euo pipefail

# Clones upstream llama.cpp at the exact verified base commit, applies our
# zero-loss RDNA 3 Vulkan + MTP + surgical COPY quantize patch, and compiles
# with -DGGML_VULKAN=ON -DGGML_NATIVE=ON.

ROOT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")/.." && pwd)"
BASE_COMMIT="dee6fc6a418d9083927f0d525787213f535c8971"
PATCH_FILE="${ROOT_DIR}/patches/llama-cpp-qwen4-rdna3-turbo.patch"
LLAMA_DIR="${ROOT_DIR}/llama.cpp"
DEPS_DIR="${ROOT_DIR}/deps"
JOBS="${JOBS:-$(nproc)}"

if [[ ! -f "${PATCH_FILE}" ]]; then
  echo "ERROR: Patch file not found: ${PATCH_FILE}" >&2
  exit 1
fi

# 1. Clone llama.cpp at exact base commit if missing
if [[ ! -d "${LLAMA_DIR}/.git" ]]; then
  echo "==> Cloning ggml-org/llama.cpp..."
  git clone https://github.com/ggml-org/llama.cpp.git "${LLAMA_DIR}"
  git -C "${LLAMA_DIR}" checkout "${BASE_COMMIT}"
else
  echo "==> Existing llama.cpp checkout detected at ${LLAMA_DIR}"
fi

# 2. Apply custom RDNA 3 + Qwen4 MTP patch cleanly if not already applied
if git -C "${LLAMA_DIR}" apply --reverse --check "${PATCH_FILE}" 2>/dev/null; then
  echo "==> Patch already applied."
else
  echo "==> Applying ${PATCH_FILE}..."
  git -C "${LLAMA_DIR}" apply --check "${PATCH_FILE}"
  git -C "${LLAMA_DIR}" apply "${PATCH_FILE}"
fi

# 3. Bootstrap local SPIRV-Headers if not installed system-wide
CMAKE_EXTRA=()
if [[ -d "${DEPS_DIR}/install/share/cmake/SPIRV-Headers" ]]; then
  CMAKE_EXTRA+=("-DCMAKE_PREFIX_PATH=${DEPS_DIR}/install")
elif ! find /usr/share /usr/lib /usr/local -name "SPIRV-HeadersConfig.cmake" 2>/dev/null | grep -q .; then
  echo "==> System SPIRV-Headers CMake config not found; bootstrapping local SPIRV-Headers..."
  mkdir -p "${DEPS_DIR}"
  if [[ ! -d "${DEPS_DIR}/SPIRV-Headers/.git" ]]; then
    git clone --depth 1 https://github.com/KhronosGroup/SPIRV-Headers.git "${DEPS_DIR}/SPIRV-Headers"
  fi
  cmake -S "${DEPS_DIR}/SPIRV-Headers" -B "${DEPS_DIR}/SPIRV-Headers/build" \
    -DCMAKE_INSTALL_PREFIX="${DEPS_DIR}/install"
  cmake --install "${DEPS_DIR}/SPIRV-Headers/build"
  CMAKE_EXTRA+=("-DCMAKE_PREFIX_PATH=${DEPS_DIR}/install")
fi

# 4. Configure and build Vulkan + Native binaries
echo "==> Configuring llama.cpp (Vulkan + Native, Release)..."
cmake -S "${LLAMA_DIR}" -B "${LLAMA_DIR}/build" \
  -DCMAKE_BUILD_TYPE=Release \
  -DGGML_VULKAN=ON \
  -DGGML_NATIVE=ON \
  "${CMAKE_EXTRA[@]}"

echo "==> Building binaries using ${JOBS} threads..."
cmake --build "${LLAMA_DIR}/build" \
  --target llama-server llama-cli llama-quantize llama-imatrix llama-perplexity llama-bench \
  -j "${JOBS}"

echo "==> Done! Binaries ready in ${LLAMA_DIR}/build/bin"
