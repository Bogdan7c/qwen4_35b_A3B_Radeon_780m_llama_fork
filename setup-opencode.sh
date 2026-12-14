#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
TEMPLATE_FILE="${SCRIPT_DIR}/configs/opencode.json"

HOST="${HOST:-127.0.0.1}"
PORT="${PORT:-8080}"
PROVIDER_ID="llama-cpp"
MODEL_ID="Qwen4-35B-A3B-Uncensored"
SET_DEFAULT=0
REMOVE=0
CONFIG_PATH="${OPENCODE_CONFIG:-}"

usage() {
  cat <<'EOF'
Usage: ./setup-opencode.sh [OPTIONS]

Registers the local llama.cpp Qwen4 1M Turbo provider in your OpenCode v2 config
without overwriting existing providers, MCP servers, or plugins, and runs
`opencode reload` so the model is immediately selectable via `/models`.

Options:
  --set-default       Also set llama-cpp/Qwen4-35B-A3B-Uncensored as the default model
  --remove            Remove the llama-cpp provider from OpenCode config
  --host HOST         Server host (default: 127.0.0.1, or HOST env var)
  --port PORT         Server port (default: 8080, or PORT env var)
  --config PATH       Path to target opencode.jsonc / opencode.json
  -h, --help          Show this help
EOF
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --set-default|--default)
      SET_DEFAULT=1
      shift
      ;;
    --remove|--uninstall)
      REMOVE=1
      shift
      ;;
    --host)
      HOST="$2"
      shift 2
      ;;
    --port)
      PORT="$2"
      shift 2
      ;;
    --config)
      CONFIG_PATH="$2"
      shift 2
      ;;
    -h|--help)
      usage
      exit 0
      ;;
    *)
      echo "ERROR: Unknown option: $1" >&2
      usage >&2
      exit 1
      ;;
  esac
done

if [[ ! -f "${TEMPLATE_FILE}" ]]; then
  echo "ERROR: Template config not found: ${TEMPLATE_FILE}" >&2
  exit 1
fi

if [[ -z "${CONFIG_PATH}" ]]; then
  OPENCODE_DIR="${XDG_CONFIG_HOME:-${HOME}/.config}/opencode"
  if [[ -f "${OPENCODE_DIR}/opencode.jsonc" ]]; then
    CONFIG_PATH="${OPENCODE_DIR}/opencode.jsonc"
  elif [[ -f "${OPENCODE_DIR}/opencode.json" ]]; then
    CONFIG_PATH="${OPENCODE_DIR}/opencode.json"
  else
    CONFIG_PATH="${OPENCODE_DIR}/opencode.jsonc"
  fi
fi

BASE_URL="http://${HOST}:${PORT}/v1"

python3 - "${TEMPLATE_FILE}" "${CONFIG_PATH}" "${PROVIDER_ID}" "${MODEL_ID}" "${BASE_URL}" "${SET_DEFAULT}" "${REMOVE}" <<'PY'
import json
import os
import shutil
import stat
import sys
import tempfile

template_path, target_path, provider_id, model_id, base_url, set_default_str, remove_str = sys.argv[1:8]
set_default = set_default_str == "1"
remove_mode = remove_str == "1"


def strip_jsonc(text: str) -> str:
    """Strip // comments, /* */ comments, and trailing commas outside JSON strings."""
    out = []
    i = 0
    n = len(text)
    in_str = False
    escape = False
    while i < n:
        ch = text[i]
        if in_str:
            out.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
            continue

        if ch == '"':
            in_str = True
            out.append(ch)
            i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "/":
            i += 2
            while i < n and text[i] not in ("\n", "\r"):
                i += 1
        elif ch == "/" and i + 1 < n and text[i + 1] == "*":
            i += 2
            while i + 1 < n and not (text[i] == "*" and text[i + 1] == "/"):
                i += 1
            i += 2
        else:
            out.append(ch)
            i += 1

    no_comments = "".join(out)

    # Remove trailing commas before } or ] outside strings
    cleaned = []
    in_str = False
    escape = False
    m = len(no_comments)
    i = 0
    while i < m:
        ch = no_comments[i]
        if in_str:
            cleaned.append(ch)
            if escape:
                escape = False
            elif ch == "\\":
                escape = True
            elif ch == '"':
                in_str = False
            i += 1
            continue

        if ch == '"':
            in_str = True
            cleaned.append(ch)
            i += 1
        elif ch == ",":
            j = i + 1
            while j < m and no_comments[j] in " \t\r\n":
                j += 1
            if j < m and no_comments[j] in "}]":
                i += 1
                continue
            cleaned.append(ch)
            i += 1
        else:
            cleaned.append(ch)
            i += 1

    return "".join(cleaned)


with open(template_path, "r", encoding="utf-8") as f:
    template = json.load(f)

existed = os.path.exists(target_path)
orig_mode = stat.S_IMODE(os.stat(target_path).st_mode) if existed else 0o600

if existed:
    with open(target_path, "r", encoding="utf-8") as f:
        raw = f.read().strip()
    data = json.loads(strip_jsonc(raw)) if raw else {}
    if not isinstance(data, dict):
        raise SystemExit(f"ERROR: Existing config at {target_path} is not a JSON object.")
else:
    if remove_mode:
        print(f"Config not found at {target_path}; nothing to remove.")
        sys.exit(0)
    data = {"$schema": "https://opencode.ai/config.json"}

if existed:
    backup_path = target_path + ".qwen4.backup"
    if not os.path.exists(backup_path):
        shutil.copy2(target_path, backup_path)
        print(f"Backup saved: {backup_path}")

if remove_mode:
    providers = data.get("providers")
    removed = False
    if isinstance(providers, dict) and provider_id in providers:
        del providers[provider_id]
        removed = True
        if not providers:
            del data["providers"]
    # Also clean legacy v1 key if present
    legacy = data.get("provider")
    if isinstance(legacy, dict) and provider_id in legacy:
        del legacy[provider_id]
        removed = True
        if not legacy:
            del data["provider"]
    cur_model = data.get("model")
    if (isinstance(cur_model, str) and cur_model.startswith(f"{provider_id}/")) or (
        isinstance(cur_model, dict) and cur_model.get("providerID") == provider_id
    ):
        del data["model"]
        removed = True
    if not removed:
        print(f"Provider '{provider_id}' was not present in {target_path}.")
        sys.exit(0)
else:
    if "$schema" not in data:
        data["$schema"] = "https://opencode.ai/config.json"

    provider_cfg = template["providers"][provider_id]
    provider_cfg.setdefault("settings", {})["baseURL"] = base_url

    providers = data.setdefault("providers", {})
    if not isinstance(providers, dict):
        raise SystemExit(f"ERROR: 'providers' in {target_path} is not an object.")
    providers[provider_id] = provider_cfg

    # Remove deprecated v1 entry for the same provider ID if it existed
    legacy = data.get("provider")
    if isinstance(legacy, dict) and provider_id in legacy:
        del legacy[provider_id]
        if not legacy:
            del data["provider"]

    if set_default:
        data["model"] = f"{provider_id}/{model_id}"

target_dir = os.path.dirname(os.path.abspath(target_path))
os.makedirs(target_dir, exist_ok=True)

fd, tmp_path = tempfile.mkstemp(prefix=".opencode-cfg-", dir=target_dir)
try:
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
        f.write("\n")
    os.chmod(tmp_path, orig_mode)
    os.replace(tmp_path, target_path)
except Exception:
    if os.path.exists(tmp_path):
        os.unlink(tmp_path)
    raise

if remove_mode:
    print(f"Removed '{provider_id}' from {target_path}")
else:
    print(f"Updated {target_path} with provider '{provider_id}' ({base_url})")
    if set_default:
        print(f"Default model set to: {provider_id}/{model_id}")
PY

OPENCODE_BIN="$(command -v opencode 2>/dev/null || true)"
if [[ -z "${OPENCODE_BIN}" && -x "${HOME}/.opencode/bin/opencode" ]]; then
  OPENCODE_BIN="${HOME}/.opencode/bin/opencode"
fi

if [[ -n "${OPENCODE_BIN}" ]]; then
  if "${OPENCODE_BIN}" reload >/dev/null 2>&1; then
    echo "Reloaded OpenCode configuration."
  else
    echo "NOTE: Could not live-reload OpenCode (restart OpenCode or run '/reload' inside it)."
  fi

  if [[ "${REMOVE}" == "0" ]]; then
    if "${OPENCODE_BIN}" models 2>/dev/null | grep -Fxq "${PROVIDER_ID}/${MODEL_ID}"; then
      echo "Verified in OpenCode: ${PROVIDER_ID}/${MODEL_ID} is ready to select."
    else
      echo "WARNING: '${PROVIDER_ID}/${MODEL_ID}' did not appear in 'opencode models' yet — check 'opencode debug config'." >&2
    fi
  fi
else
  echo "NOTE: 'opencode' CLI not found in PATH; restart OpenCode to pick up the updated config."
fi

if [[ "${REMOVE}" == "0" ]]; then
  cat <<EOF

Next steps:
  1. Start local server:  ./start-server.sh
  2. Open OpenCode and select: Local llama.cpp (Qwen4 1M) -> Qwen4-35B-A3B-Uncensored (1M Turbo)
     (or run ./setup-opencode.sh --set-default to make it the default model)
EOF
fi
