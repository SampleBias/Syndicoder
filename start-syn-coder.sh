#!/usr/bin/env bash
# Syndicoder launcher: install llama-server if needed, pick and download a GGUF
# sized for this machine, start the local model server, then run the harness.
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Promote inherited legacy variables before consulting any configuration file.
# Presence counts even when a value is empty. Never evaluate a setting as code.
normalize_environment() {
  local legacy key
  for legacy in "${!NEMO_@}"; do
    [[ "$legacy" =~ ^NEMO_[A-Z0-9_]+$ ]] || continue
    key="SYN_CODER_${legacy#NEMO_}"
    if [[ -z "${!key+x}" ]]; then export "$key=${!legacy}"; fi
  done
}
normalize_environment
WORKSPACE="${SYN_CODER_WORKSPACE:-$PWD}"
export SYN_CODER_WORKSPACE="$WORKSPACE"

# Configuration is data, not shell code. Environment overrides file values.
# Settings that choose an executable or widen what the model may do.
is_privileged_setting() {
  case "$1" in
    SYN_CODER_PERMISSION) [[ "$2" == trusted ]] ;;
    SYN_CODER_PYTHON_LSP) [[ ! "$2" =~ ^(auto|off|0|false)?$ ]] ;;
    SYN_CODER_PYTHON_LSP_COMMAND|SYN_CODER_LAUNCHER|SYN_CODER_LLAMA_SERVER|SYN_CODER_LLAMA_REPO|SYN_CODER_CLI|SYN_CODER_BASH) return 0 ;;
    # These select the config file or executable directory for a child launcher.
    SYN_CODER_CONFIG|SYN_CODER_WORKSPACE|SYN_CODER_VENDOR_DIR) return 0 ;;
    *) return 1 ;;
  esac
}

load_config() {
  local config="${SYN_CODER_CONFIG:-$WORKSPACE/.env}" line key value prefix workspace_config=0
  local -a legacy
  local count=0 i
  [[ -f "$config" ]] || return 0
  # A .env found in some other project may not be the user's own file. The
  # checkout's .env and an explicitly selected SYN_CODER_CONFIG are trusted.
  if [[ -z "${SYN_CODER_CONFIG:-}" && "$WORKSPACE" != "$ROOT" ]]; then workspace_config=1; fi
  while IFS= read -r line || [[ -n "$line" ]]; do
    line="${line%$'\r'}"
    line="${line#"${line%%[![:space:]]*}"}"
    line="${line%"${line##*[![:space:]]}"}"
    [[ "$line" =~ ^[[:space:]]*(#|$) ]] && continue
    line="${line#export }"
    [[ "$line" == SYN_CODER_* || "$line" == NEMO_* ]] || continue
    if [[ ! "$line" =~ ^(SYN_CODER_|NEMO_)([A-Z0-9_]+)=(.*)$ ]]; then
      echo "Invalid Syndicoder config line; use SYN_CODER_KEY=literal-value" >&2; exit 1
    fi
    prefix="${BASH_REMATCH[1]}"; key="SYN_CODER_${BASH_REMATCH[2]}"; value="${BASH_REMATCH[3]}"
    if [[ "$value" == \"*\" || "$value" == \'*\' ]]; then
      value="${value:1:${#value}-2}"
    else
      value="${value%% #*}"
    fi
    if [[ "$workspace_config" == 1 ]] && is_privileged_setting "$key" "$value"; then
      echo "Ignoring $key from $config: set it in the environment or use SYN_CODER_CONFIG" >&2
      continue
    fi
    if [[ -n "${!key+x}" ]]; then continue; fi
    if [[ "$prefix" == SYN_CODER_ ]]; then
      export "$key=$value"
    else
      # Defer legacy assignments until every canonical spelling has been seen.
      legacy[count++]="$key=$value"
    fi
  done < "$config"
  for ((i=0; i<count; i++)); do
    key="${legacy[i]%%=*}"
    if [[ -z "${!key+x}" ]]; then export "${legacy[i]}"; fi
  done
}
load_config

LEGACY_DATA_ROOT=""
if [[ -f "$ROOT/Cargo.toml" ]]; then
  DATA_ROOT="$ROOT"
else
  DATA_ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/syn-coder"
  LEGACY_DATA_ROOT="${XDG_DATA_HOME:-$HOME/.local/share}/nemocode"
fi

MODELS_DIR="${SYN_CODER_MODELS_DIR:-$DATA_ROOT/models}"
HOST="${SYN_CODER_HOST:-127.0.0.1}"
PORT="${SYN_CODER_PORT:-8080}"
GPU_LAYERS="${SYN_CODER_GPU_LAYERS:-auto}"
FIT="${SYN_CODER_FIT:-on}"
THREADS="${SYN_CODER_THREADS:-}"
PARALLEL="${SYN_CODER_PARALLEL:-1}"
FLASH_ATTN="${SYN_CODER_FLASH_ATTN:-on}"
BATCH="${SYN_CODER_BATCH:-2048}"
UBATCH="${SYN_CODER_UBATCH:-512}"
CACHE_TYPE_K="${SYN_CODER_CACHE_TYPE_K:-q8_0}"
CACHE_TYPE_V="${SYN_CODER_CACHE_TYPE_V:-q8_0}"
MLOCK="${SYN_CODER_MLOCK:-0}"
# Filled in by select_model once the helpers below are defined.
MODEL_PRESET="" MODEL_REPO="" MODEL_FILE="" MODEL_PATH="" MODEL_REVISION=""
MODEL_SHA256="" MODEL_BYTES="" MODEL_ALIAS="" MODEL_TOOL_DIALECT="" HF_URL="" CTX=""

VENDOR_DIR="${SYN_CODER_VENDOR_DIR:-$DATA_ROOT/.vendor/llama.cpp}"
LLAMA_REPO="${SYN_CODER_LLAMA_REPO:-ggml-org/llama.cpp}"
# Empty means "latest GitHub release".
LLAMA_RELEASE="${SYN_CODER_LLAMA_RELEASE:-}"
if [[ -n "$LLAMA_RELEASE" && ! "$LLAMA_RELEASE" =~ ^b[0-9]+$ ]]; then
  echo "SYN_CODER_LLAMA_RELEASE must be an official b<number> release tag" >&2; exit 1
fi

SERVER_PID=""
MODEL_TRANSFER_PID=""
SERVER_LOG="${SYN_CODER_SERVER_LOG:-$DATA_ROOT/.syn-coder-server.log}"
LLAMA_LIB_DIR=""

cleanup() {
  stop_model_transfer
  if [[ -n "${SERVER_PID}" ]] && kill -0 "${SERVER_PID}" 2>/dev/null; then
    kill "${SERVER_PID}" 2>/dev/null || true
    wait "${SERVER_PID}" 2>/dev/null || true
  fi
}

stop_model_transfer() {
  if [[ -n "${MODEL_TRANSFER_PID}" ]]; then
    kill "$MODEL_TRANSFER_PID" 2>/dev/null || true
    wait "$MODEL_TRANSFER_PID" 2>/dev/null || true
    MODEL_TRANSFER_PID=""
  fi
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM

print_banner() {
  if [[ -r "$ROOT/templates/syn-coder-banner.txt" ]]; then
    cat "$ROOT/templates/syn-coder-banner.txt" >&2
  else
    printf 'Syndicoder\n' >&2
  fi
  printf '\n' >&2
}

log() {
  echo "$@" >&2
}

checksum_of() {
  if command -v sha256sum >/dev/null 2>&1; then sha256sum "$1" | cut -d ' ' -f 1
  else shasum -a 256 "$1" | cut -d ' ' -f 1; fi
}

require_cmd() {
  if ! command -v "$1" >/dev/null 2>&1; then
    log "Missing required command: $1"
    log "$2"
    exit 1
  fi
}

os_name() {
  local name
  name="$(uname -s | tr '[:upper:]' '[:lower:]')"
  case "$name" in
    # Git Bash, MSYS2 and Cygwin all run native Windows programs.
    mingw*|msys*|cygwin*) echo "windows" ;;
    *) echo "$name" ;;
  esac
}

arch_name() {
  local arch
  arch="$(uname -m)"
  case "$arch" in
    x86_64|amd64) echo "x64" ;;
    aarch64|arm64) echo "arm64" ;;
    s390x) echo "s390x" ;;
    *) echo "$arch" ;;
  esac
}

has_vulkan() {
  if [[ "${SYN_CODER_LLAMA_BACKEND:-}" == "cpu" ]]; then
    return 1
  fi
  if [[ "${SYN_CODER_LLAMA_BACKEND:-}" == "vulkan" ]]; then
    return 0
  fi
  if gpu_offload_disabled; then
    return 1
  fi
  command -v vulkaninfo >/dev/null 2>&1 && vulkaninfo --summary >/dev/null 2>&1 && return 0
  # Windows GPU drivers install the Vulkan loader; vulkaninfo is rarely present.
  if [[ "$(os_name)" == windows && -f "${SYSTEMROOT:-C:\\Windows}/System32/vulkan-1.dll" ]]; then
    return 0
  fi
  return 1
}

has_cuda() {
  [[ "${SYN_CODER_LLAMA_BACKEND:-}" == "cuda" ]] && return 0
  [[ -n "${SYN_CODER_LLAMA_BACKEND:-}" ]] && return 1
  gpu_offload_disabled && return 1
  command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi -L >/dev/null 2>&1
}

has_rocm() {
  if [[ "${SYN_CODER_LLAMA_BACKEND:-}" == "rocm" ]]; then
    return 0
  fi
  if [[ "${SYN_CODER_LLAMA_BACKEND:-}" == "cpu" || "${SYN_CODER_LLAMA_BACKEND:-}" == "vulkan" ]]; then
    return 1
  fi
  if gpu_offload_disabled; then
    return 1
  fi
  command -v rocminfo >/dev/null 2>&1 || [[ -d /opt/rocm ]]
}

# File name of the build for this machine, chosen from the release's own file
# list so version suffixes (cuda-12.8, rocm-10.0) are never hardcoded here.
release_asset_name() {
  local tag="$1"
  local os arch pattern asset
  os="$(os_name)"
  arch="$(arch_name)"

  case "$os" in
    linux)
      case "$arch" in
        x64)
          if has_cuda; then
            pattern='ubuntu-cuda-[0-9.]+-x64\.tar\.gz'
          elif has_rocm; then
            pattern='ubuntu-rocm-[0-9.]+-x64\.tar\.gz'
          elif has_vulkan; then
            pattern='ubuntu-vulkan-x64\.tar\.gz'
          else
            pattern='ubuntu-x64\.tar\.gz'
          fi
          ;;
        arm64)
          if has_vulkan; then
            pattern='ubuntu-vulkan-arm64\.tar\.gz'
          else
            pattern='ubuntu-arm64\.tar\.gz'
          fi
          ;;
        s390x)
          pattern='ubuntu-s390x\.tar\.gz'
          ;;
        *)
          echo "Unsupported Linux architecture for auto-install: $arch" >&2
          exit 1
          ;;
      esac
      ;;
    windows)
      case "$arch" in
        x64|arm64) ;;
        *)
          echo "Unsupported Windows architecture for auto-install: $arch" >&2
          exit 1
          ;;
      esac
      # Vulkan runs on NVIDIA, AMD and Intel GPUs from one 40 MB download. The
      # CUDA build needs a further 400 MB of runtime libraries, so it is opt-in.
      if [[ "${SYN_CODER_LLAMA_BACKEND:-}" == "cuda" ]]; then
        pattern="win-cuda-[0-9.]+-${arch}\\.zip"
      elif has_vulkan; then
        pattern="win-vulkan-${arch}\\.zip"
      else
        pattern="win-cpu-${arch}\\.zip"
      fi
      ;;
    darwin)
      case "$arch" in
        arm64|x64) pattern="macos-${arch}\\.tar\\.gz" ;;
        *)
          echo "Unsupported macOS architecture for auto-install: $arch" >&2
          exit 1
          ;;
      esac
      ;;
    *)
      echo "Unsupported OS for auto-install of llama-server: $os" >&2
      echo "Install llama.cpp manually: https://github.com/ggml-org/llama.cpp" >&2
      exit 1
      ;;
  esac

  asset="$(curl -fsSL "https://api.github.com/repos/${LLAMA_REPO}/releases/tags/${tag}" \
    | sed -n 's/.*"name":[[:space:]]*"\([^"]*\)".*/\1/p' \
    | grep -E "^llama-${tag}-bin-${pattern}\$" | sort | head -n 1)" || true
  if [[ -z "$asset" ]]; then
    echo "llama.cpp release $tag has no build matching ${pattern}." >&2
    echo "Set SYN_CODER_LLAMA_BACKEND (cpu, vulkan, cuda, rocm) or SYN_CODER_LLAMA_SERVER." >&2
    return 1
  fi
  echo "$asset"
}

resolve_release_tag() {
  if [[ -n "$LLAMA_RELEASE" ]]; then
    echo "$LLAMA_RELEASE"
    return 0
  fi

  local api="https://api.github.com/repos/${LLAMA_REPO}/releases" tag=""
  tag="$(curl -fsSL "$api/latest" | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1)" || true
  # llama.cpp's "latest" release is now a version tag (v0.9.0) with no binaries,
  # only a pointer to the b<number> build that carries them.
  if [[ ! "$tag" =~ ^b[0-9]+$ ]]; then
    tag="$(curl -fsSL "https://github.com/${LLAMA_REPO}/releases/latest/download/nightly-tag.txt" 2>/dev/null \
      | tr -d '[:space:]')" || true
  fi
  if [[ ! "$tag" =~ ^b[0-9]+$ ]]; then
    tag="$(curl -fsSL "$api?per_page=30" \
      | sed -n 's/.*"tag_name":[[:space:]]*"\(b[0-9][0-9]*\)".*/\1/p' | head -n 1)" || true
  fi
  if [[ ! "$tag" =~ ^b[0-9]+$ ]]; then
    echo "Failed to resolve a llama.cpp build tag from GitHub; set SYN_CODER_LLAMA_RELEASE=b<number>." >&2
    exit 1
  fi
  echo "$tag"
}

find_runtime_in() {
  local dir="$1" candidate
  [[ -d "$dir" ]] || return 1
  for candidate in "$dir/${LLAMA_RELEASE:-current}/llama-server"{,.exe}; do
    if [[ -f "$candidate" && -x "$candidate" ]]; then
      echo "$candidate"; return 0
    fi
  done
  [[ -z "$LLAMA_RELEASE" ]] || return 1

  # Older/manual extracts may leave versioned directories.
  while IFS= read -r candidate; do
    if [[ -x "$candidate" ]]; then
      echo "$candidate"
      return 0
    fi
  done < <(find "$dir" -type f \( -name 'llama-server' -o -name 'llama-server.exe' \) 2>/dev/null | sort -r)
  return 1
}

find_vendored_llama_server() {
  find_runtime_in "$VENDOR_DIR" && return 0
  [[ -n "$LEGACY_DATA_ROOT" && -z "${SYN_CODER_VENDOR_DIR:-}" ]] || return 1
  find_runtime_in "$LEGACY_DATA_ROOT/.vendor/llama.cpp"
}

find_system_llama_server() {
  if [[ -n "${SYN_CODER_LLAMA_SERVER:-}" ]]; then
    if [[ -x "${SYN_CODER_LLAMA_SERVER}" ]]; then
      echo "${SYN_CODER_LLAMA_SERVER}"
      return 0
    fi
    echo "SYN_CODER_LLAMA_SERVER is set but not executable: ${SYN_CODER_LLAMA_SERVER}" >&2
    exit 1
  fi

  if command -v llama-server >/dev/null 2>&1; then
    command -v llama-server
    return 0
  fi

  if command -v llama.cpp-server >/dev/null 2>&1; then
    command -v llama.cpp-server
    return 0
  fi

  local candidate
  for candidate in \
    "$HOME/.local/bin/llama-server" \
    "/usr/local/bin/llama-server" \
    "/opt/homebrew/bin/llama-server"
  do
    if [[ -x "$candidate" ]]; then
      echo "$candidate"
      return 0
    fi
  done

  return 1
}

extract_runtime_archive() {
  local archive="$1" destination="$2"
  case "$archive" in
    *.zip)
      if command -v unzip >/dev/null 2>&1; then
        unzip -q -o "$archive" -d "$destination"
      else
        # Windows ships bsdtar, which reads zip files.
        tar -xf "$archive" -C "$destination"
      fi
      ;;
    *) tar -xzf "$archive" -C "$destination" --strip-components=1 ;;
  esac
}

# Point `current` at the installed release. Git Bash cannot create symlinks
# without extra privileges and would copy the whole directory instead, so on
# Windows the newest versioned directory is found by search.
link_current_runtime() {
  if [[ "$(os_name)" != windows ]]; then
    ln -sfn "$1" "$2"
  fi
}

runtime_archive_path() {
  local dest="$VENDOR_DIR/downloads/$1" legacy="$LEGACY_DATA_ROOT/.vendor/llama.cpp/downloads/$1"
  if [[ -n "$LEGACY_DATA_ROOT" && -z "${SYN_CODER_VENDOR_DIR:-}" && ! -f "$dest" && -f "$legacy" ]]; then
    printf '%s\n' "$legacy"
  else
    printf '%s\n' "$dest"
  fi
}

install_llama_server() {
  require_cmd curl "Install curl so the launcher can download llama.cpp."
  require_cmd tar "Install tar so the launcher can extract llama.cpp."

  local tag asset url archive extract_dir current_link
  tag="$(resolve_release_tag)"
  asset="$(release_asset_name "$tag")"
  url="https://github.com/${LLAMA_REPO}/releases/download/${tag}/${asset}"
  archive="$(runtime_archive_path "$asset")"
  extract_dir="$VENDOR_DIR/${tag}"
  current_link="$VENDOR_DIR/current"

  mkdir -p "$VENDOR_DIR/downloads"

  if [[ -x "$extract_dir/llama-server" ]]; then
    link_current_runtime "$extract_dir" "$current_link"
    log "Using cached llama-server from $extract_dir"
    return 0
  fi

  log "llama-server not found; installing llama.cpp automatically"
  log "  release : $tag"
  log "  asset   : $asset"
  log "  dest    : $extract_dir"
  log

  if [[ ! -f "$archive" ]]; then
    log "Downloading $url"
    curl -L --fail --progress-bar -o "${archive}.partial" "$url"
    mv "${archive}.partial" "$archive"
  else
    log "Using cached archive: $archive"
  fi

  local archive_hash
  archive_hash="$(checksum_of "$archive")"
  if [[ -n "${SYN_CODER_LLAMA_SHA256:-}" && "$archive_hash" != "$SYN_CODER_LLAMA_SHA256" ]]; then
    log "Runtime archive checksum mismatch"; return 1
  fi

  # Never recursively remove a path derived from configuration.
  if [[ -e "$extract_dir" ]]; then
    mv "$extract_dir" "${extract_dir}.previous.$(date +%s)"
  fi
  mkdir -p "$extract_dir"
  extract_runtime_archive "$archive" "$extract_dir"
  if [[ "$asset" == *-win-cuda-* ]]; then
    # The Windows CUDA build ships without the CUDA runtime DLLs.
    local runtime="cudart-llama-bin-${asset#*-bin-}" runtime_archive
    runtime_archive="$(runtime_archive_path "$runtime")"
    if [[ ! -f "$runtime_archive" ]]; then
      log "Downloading CUDA runtime libraries: $runtime"
      curl -L --fail --progress-bar -o "$runtime_archive.partial" \
        "https://github.com/${LLAMA_REPO}/releases/download/${tag}/${runtime}"
      mv "$runtime_archive.partial" "$runtime_archive"
    fi
    extract_runtime_archive "$runtime_archive" "$extract_dir"
  fi

  if [[ ! -x "$extract_dir/llama-server" ]]; then
    log "Downloaded llama.cpp archive, but llama-server was not found inside it."
    exit 1
  fi

  chmod +x "$extract_dir/llama-server"
  printf '%s\n' "release=$tag" "asset=$asset" "archive_sha256=$archive_hash" "backend=${SYN_CODER_LLAMA_BACKEND:-auto}" > "$extract_dir/runtime.meta"
  link_current_runtime "$extract_dir" "$current_link"
  log "Installed llama-server to $extract_dir"
}

ensure_llama_server() {
  local path

  if [[ -n "${SYN_CODER_LLAMA_SERVER:-}" ]]; then
    find_system_llama_server; return
  fi
  if [[ -n "$LLAMA_RELEASE" ]]; then
    if path="$(find_vendored_llama_server)"; then echo "$path"; return 0; fi
    install_llama_server
    find_vendored_llama_server
    return
  fi

  if path="$(find_system_llama_server)"; then
    echo "$path"
    return 0
  fi

  if path="$(find_vendored_llama_server)"; then
    echo "$path"
    return 0
  fi

  install_llama_server

  if path="$(find_vendored_llama_server)"; then
    echo "$path"
    return 0
  fi

  echo "Failed to install llama-server automatically." >&2
  exit 1
}

download_model() {
  mkdir -p "$MODELS_DIR"
  mkdir -p "$(dirname "$MODEL_PATH")"

  if [[ -f "$MODEL_PATH" ]]; then
    log "Model already present: $MODEL_PATH"
    verify_model quick
    return 0
  fi

  local tmp="${MODEL_PATH}.partial" size_note="This" free_kb=""
  if [[ -n "$MODEL_BYTES" ]]; then
    size_note="This is about $(format_gb "$MODEL_BYTES") GB and"
    # Fail before a long download rather than at the end of it.
    free_kb="$(df -Pk "$(dirname "$MODEL_PATH")" 2>/dev/null | awk 'NR==2 {print $4}' || true)"
    if [[ ! -e "$tmp" && "$free_kb" =~ ^[0-9]+$ ]] && (( free_kb < MODEL_BYTES / 1024 )); then
      log "Not enough free disk space for ${MODEL_FILE}: need $(format_gb "$MODEL_BYTES") GB in $(dirname "$MODEL_PATH")."
      log "Free some space, set SYN_CODER_MODELS_DIR, or pick a smaller model such as lucy or phi."
      exit 1
    fi
  fi

  log "Downloading ${MODEL_FILE}"
  log "From: ${HF_URL}"
  log "To:   ${MODEL_PATH}"
  log "${size_note} only happens once. An interrupted download resumes."

  if command -v curl >/dev/null 2>&1; then
    curl -L --fail --progress-bar -C - -o "$tmp" "$HF_URL" &
    MODEL_TRANSFER_PID=$!
  elif command -v wget >/dev/null 2>&1; then
    wget -c -O "$tmp" "$HF_URL" &
    MODEL_TRANSFER_PID=$!
  else
    log "Need curl or wget to download the model."
    exit 1
  fi
  if ! wait "$MODEL_TRANSFER_PID"; then
    MODEL_TRANSFER_PID=""
    log "Download failed. Run again to resume, or delete $tmp to start over."
    return 1
  fi
  MODEL_TRANSFER_PID=""
  mv "$tmp" "$MODEL_PATH"

  if ! verify_model; then
    # Do not leave a bad file where the next launch would load it.
    mv "$MODEL_PATH" "${MODEL_PATH}.corrupt"
    log "Moved the bad download to ${MODEL_PATH}.corrupt; run again to download a fresh copy."
    exit 1
  fi
}

# verify_model quick: trust a checksum recorded after the file was last written,
# so every launch does not re-read a multi-gigabyte model from a slow disk.
verify_model() {
  [[ -s "$MODEL_PATH" ]] || { log "Missing or empty model: $MODEL_PATH"; return 1; }
  local actual expected="${SYN_CODER_MODEL_SHA256:-$MODEL_SHA256}" recorded=""
  if [[ "${1:-}" == quick && "${MODEL_PATH}.sha256" -nt "$MODEL_PATH" ]]; then
    recorded="$(cut -d ' ' -f 1 "${MODEL_PATH}.sha256")"
    if [[ -n "$recorded" && ( -z "$expected" || "$recorded" == "$expected" ) ]]; then
      log "Model SHA256: $recorded (recorded; run with --model-verify to re-hash)"
      return 0
    fi
  fi
  actual="$(checksum_of "$MODEL_PATH")"
  if [[ -n "$expected" && "$actual" != "$expected" ]]; then
    log "Model checksum mismatch: expected $expected, got $actual"; return 1
  fi
  if [[ -f "${MODEL_PATH}.sha256" && -z "$expected" ]]; then
    expected="$(cut -d ' ' -f 1 "${MODEL_PATH}.sha256")"
    [[ "$actual" == "$expected" ]] || { log "Model changed since its recorded checksum"; return 1; }
  fi
  printf '%s\n' "$actual" > "${MODEL_PATH}.sha256"
  log "Model SHA256: $actual${expected:+ (verified)}"
}

gpu_offload_disabled() {
  [[ "${GPU_LAYERS}" == "0" || "${GPU_LAYERS}" == "none" || "${GPU_LAYERS}" == "off" ]]
}

format_gb() {
  awk -v bytes="$1" 'BEGIN { printf "%.1f", bytes / 1000000000 }'
}

total_ram_mib() {
  local value=""
  if [[ -r /proc/meminfo ]]; then
    value="$(awk '/^MemTotal:/ { print int($2 / 1024) }' /proc/meminfo 2>/dev/null || true)"
  elif command -v sysctl >/dev/null 2>&1; then
    value="$(sysctl -n hw.memsize 2>/dev/null | awk '{ print int($1 / 1048576) }' || true)"
  fi
  if [[ "$value" =~ ^[0-9]+$ ]]; then echo "$value"; else echo 0; fi
}

max_vram_mib() {
  local value=""
  if gpu_offload_disabled || [[ "${SYN_CODER_LLAMA_BACKEND:-}" == cpu ]]; then
    echo 0; return 0
  fi
  if [[ "$(os_name)" == darwin && "$(arch_name)" == arm64 ]]; then
    # Apple Silicon shares memory between CPU and GPU; leave a third for the system.
    echo $(( $(total_ram_mib) * 2 / 3 )); return 0
  fi
  if command -v nvidia-smi >/dev/null 2>&1; then
    value="$(nvidia-smi --query-gpu=memory.total --format=csv,noheader,nounits 2>/dev/null \
      | tr -d ' \r' | sort -n | tail -n 1 || true)"
  fi
  if [[ "$value" =~ ^[0-9]+$ ]]; then echo "$value"; else echo 0; fi
}

# Qwen 3.5 4B Q4 is the strongest Cognitive Core agent that still fits a 4 GB
# GPU or a 16 GB machine. Lucy is the fallback when that file will not fit.
recommend_cognicore() {
  local vram="${1:-}" ram="${2:-}"
  if [[ -z "$vram" ]]; then vram="$(max_vram_mib)"; fi
  if [[ -z "$ram" ]]; then ram="$(total_ram_mib)"; fi
  if (( vram >= 3500 || ram >= 8000 )); then echo qwen; else echo lucy; fi
}

# 8192 is enough for the agent loop these models were trained in (4096) plus
# compaction headroom, and it keeps the KV cache small. A 16 GB GPU can hold more.
default_cognicore_ctx() {
  local preset="$1" vram="${2:-0}"
  if [[ "$preset" == falcon ]]; then echo 4096; return 0; fi
  if (( vram >= 16000 )); then echo 16384; else echo 8192; fi
}

# Publisher revision, SHA-256, and byte size for the Q4_K_M file of each model.
load_cognicore_preset() {
  repo="" file="" revision="" sha="" bytes="" dialect="" max_ctx=131072
  case "$1" in
    qwen)
      repo=S4MPL3BI4S/CogniCore-Qwen3.5-4B-GGUF
      file=CogniCore-Qwen3.5-4B-Q4_K_M.gguf bytes=2741248992
      revision=0523840ad1754650d3b42f9aa305897501ccf44f
      sha=3725c54014d5312ca88f8b6651e0bd809f006e6378b257a5d9e9115912321ea8
      dialect=qwen max_ctx=262144 ;;
    gemma)
      repo=S4MPL3BI4S/CogniCore-Gemma-4-E4B-GGUF
      file=CogniCore-Gemma-4-E4B-Q4_K_M.gguf bytes=5302274208
      revision=a6cd20aa17f8d2bbd9b36fb826a93516a91b9cca
      sha=59aa1b48abb44079764a733f79b5ced7b1ad503c82b61837e04d9d3b05fa5a17
      dialect=gemma max_ctx=131072 ;;
    phi)
      repo=S4MPL3BI4S/CogniCore-Phi-4-Mini-3.8B-GGUF
      file=CogniCore-Phi-4-Mini-3.8B-Q4_K_M.gguf bytes=2493845536
      revision=bf51fb434b70faf2ba201ed44f775abf5f37de60
      sha=df3d95895549eebaf5cdea0ee778679886a91acce35ad4a9fa98434e0420bfd6
      dialect=phi max_ctx=131072 ;;
    lucy)
      repo=S4MPL3BI4S/CogniCore-Lucy-1.7B-GGUF
      file=CogniCore-Lucy-1.7B-Q4_K_M.gguf bytes=1107414624
      revision=168e754a04fde865e59e52c652c478a3482a28c2
      sha=4bf71dcbe51825b0c72e3b6ba5a2f0c340221e4501b8aef2312390c9577c0a57
      dialect=lucy max_ctx=40960 ;;
    llama)
      repo=S4MPL3BI4S/CogniCore-Llama-3.2-3B-GGUF
      file=CogniCore-Llama-3.2-3B-Q4_K_M.gguf bytes=2019382208
      revision=d4ebcf507a20bf833b08b850102d864003e99d0f
      sha=8a013cb4b14d5e10f699508e8e8c106160f5d290c50596b84dfee7130784d8cb
      dialect=llama max_ctx=131072 ;;
    falcon)
      repo=S4MPL3BI4S/CogniCore-Falcon-7B-GGUF
      file=CogniCore-Falcon-7B-Q4_K_M.gguf bytes=4856915456
      revision=8eefa58d5c4851037a7b74ce89c8563959822cc2
      sha=13b49186475b9af09c82b3c831473de697564fdba09ec99074b558481f2d53dd
      dialect=falcon max_ctx=4096 ;;
    *) return 1 ;;
  esac
}

# One Cognitive Core Q4_K_M per preset. Each entry pins the repository revision
# and the publisher's SHA-256, so the download is verified.
select_model() {
  local repo="" file="" revision="" sha="" bytes="" dialect="" max_ctx=131072 custom=0
  MODEL_PRESET="${SYN_CODER_MODEL_PRESET:-auto}"
  if [[ -n "${SYN_CODER_MODEL_REPO:-}${SYN_CODER_MODEL_FILE:-}${SYN_CODER_MODEL_PATH:-}" ]]; then
    custom=1
  fi
  if [[ "$custom" == 1 ]]; then
    # A user-chosen file: nothing about a preset's checksum applies to it.
    MODEL_PRESET=custom
    revision=main sha="" bytes="" dialect=""
    if [[ -n "${SYN_CODER_MODEL_PATH:-}" && -z "${SYN_CODER_MODEL_FILE:-}" ]]; then
      file="$(basename -- "$SYN_CODER_MODEL_PATH")"
    fi
  else
    if [[ "$MODEL_PRESET" == auto ]]; then MODEL_PRESET="$(recommend_cognicore)"; fi
    if ! load_cognicore_preset "$MODEL_PRESET"; then
      echo "SYN_CODER_MODEL_PRESET must be auto, qwen, gemma, phi, lucy, llama, or falcon" >&2
      exit 1
    fi
  fi
  MODEL_REPO="${SYN_CODER_MODEL_REPO:-$repo}"
  MODEL_FILE="${SYN_CODER_MODEL_FILE:-$file}"
  MODEL_PATH="${SYN_CODER_MODEL_PATH:-$MODELS_DIR/$MODEL_FILE}"
  if [[ -n "$LEGACY_DATA_ROOT" && -z "${SYN_CODER_MODEL_PATH:-}${SYN_CODER_MODELS_DIR:-}" && "$MODEL_FILE" != */* ]]; then
    local legacy_model="$LEGACY_DATA_ROOT/models/$MODEL_FILE"
    # Prefer a completed download over either partial. Break ties at the new path.
    if [[ ! -f "$MODEL_PATH" && ( -f "$legacy_model" || ( ! -f "$MODEL_PATH.partial" && -f "$legacy_model.partial" ) ) ]]; then
      MODEL_PATH="$legacy_model"
    fi
  fi
  MODEL_REVISION="${SYN_CODER_MODEL_REVISION:-$revision}"
  # The pinned checksum only describes the pinned revision.
  if [[ "$MODEL_REVISION" != "$revision" ]]; then sha="" bytes=""; fi
  MODEL_SHA256="$sha"
  MODEL_BYTES="$bytes"
  MODEL_TOOL_DIALECT="$dialect"
  MODEL_ALIAS="${MODEL_FILE%.gguf}"
  HF_URL="https://huggingface.co/${MODEL_REPO}/resolve/${MODEL_REVISION}/${MODEL_FILE}"
  if [[ "$custom" == 1 ]]; then
    CTX="${SYN_CODER_CTX:-8192}"
  else
    if [[ -n "${SYN_CODER_CTX:-}" ]]; then CTX="$SYN_CODER_CTX"; else CTX="$(default_cognicore_ctx "$MODEL_PRESET" "$(max_vram_mib)")"; fi
    if [[ "$CTX" =~ ^[0-9]+$ && "$max_ctx" =~ ^[0-9]+$ ]] && (( CTX > max_ctx )); then
      log "Clamping context from ${CTX} to ${max_ctx} for the ${MODEL_PRESET} Cognitive Core model."
      CTX="$max_ctx"
    fi
  fi
}

# Interactive startup can take any Cognitive Core model. Enter keeps the
# hardware recommendation. Non-interactive runs keep that recommendation.
prompt_cognicore_model() {
  [[ -t 0 && -t 1 ]] || return 0
  case "${SYN_CODER_MODEL_MENU:-}" in
     0|off|false) return 0 ;;
  esac
  [[ "${SYN_CODER_MODEL_PRESET:-auto}" == auto ]] || return 0
  [[ -z "${SYN_CODER_MODEL_REPO:-}${SYN_CODER_MODEL_FILE:-}${SYN_CODER_MODEL_PATH:-}" ]] || return 0

  local recommended="$MODEL_PRESET" choice=""
  log ""
  log "Recommended for this machine: ${recommended} (${MODEL_FILE})"
  log "Cognitive Core models (Q4_K_M). Press Enter for the recommendation."
  log "  1) qwen    Qwen3.5 4B      2.7 GB   best agent on a 4 GB GPU or 16 GB machine"
  log "  2) gemma   Gemma 4 E4B     5.3 GB   strong agent; needs more memory than a 4 GB GPU"
  log "  3) phi     Phi-4-mini 3.8B 2.5 GB"
  log "  4) lucy    Lucy 1.7B       1.1 GB   fastest, for machines that cannot hold Qwen"
  log "  5) llama   Llama 3.2 3B    2.0 GB"
  log "  6) falcon  Falcon 7B       4.9 GB   context capped at 4096"
  if ! read -r -p "Model [1-6, default ${recommended}]: " choice; then
    choice=""
  fi
  case "$(printf '%s' "$choice" | tr '[:upper:]' '[:lower:]')" in
    "") export SYN_CODER_MODEL_PRESET="$recommended" ;;
    1|qwen) export SYN_CODER_MODEL_PRESET=qwen ;;
    2|gemma) export SYN_CODER_MODEL_PRESET=gemma ;;
    3|phi) export SYN_CODER_MODEL_PRESET=phi ;;
    4|lucy) export SYN_CODER_MODEL_PRESET=lucy ;;
    5|llama) export SYN_CODER_MODEL_PRESET=llama ;;
    6|falcon) export SYN_CODER_MODEL_PRESET=falcon ;;
    *)
      log "Unknown choice '${choice}'; using ${recommended}."
      export SYN_CODER_MODEL_PRESET="$recommended"
      ;;
  esac
  select_model
}
select_model

ensure_writable_log() {
  if [[ -n "${SYN_CODER_SERVER_LOG:-}" ]]; then
    return 0
  fi
  if [[ -e "$SERVER_LOG" && ! -w "$SERVER_LOG" ]] || [[ ! -w "$(dirname "$SERVER_LOG")" ]]; then
    SERVER_LOG="${TMPDIR:-/tmp}/syn-coder-server.log"
    log "Using writable server log: $SERVER_LOG"
  fi
}

warn_if_root() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    log "Warning: running as root breaks GPU access on many setups."
    log "Prefer: ./start-syn-coder.sh   (without sudo)"
  fi
}

warn_if_low_vram() {
  if gpu_offload_disabled; then
    return 0
  fi

  local llama_server="${1:-}"
  if [[ -z "$llama_server" || ! -x "$llama_server" ]]; then
    return 0
  fi

  local devices free_mib
  devices="$(
    export LD_LIBRARY_PATH="${LLAMA_LIB_DIR:-$(dirname "$llama_server")}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    "$llama_server" --list-devices 2>/dev/null || true
  )"
  if [[ -z "$devices" ]]; then
    return 0
  fi

  free_mib="$(printf '%s\n' "$devices" | sed -n 's/.*(\([0-9][0-9]*\) MiB free).*/\1/p' | sort -n | tail -n 1)"
  if [[ -z "$free_mib" ]]; then
    return 0
  fi

  if [[ "$free_mib" -lt 2048 ]]; then
    log "Warning: GPU reports only ${free_mib} MiB free VRAM."
    if command -v nvidia-smi >/dev/null 2>&1; then
      nvidia-smi --query-compute-apps=pid,process_name,used_memory --format=csv,noheader 2>/dev/null \
        | sed '/^$/d' \
        | while IFS= read -r line; do
            log "  in use: $line"
          done || true
    fi
    if [[ "$GPU_LAYERS" != "auto" && "$GPU_LAYERS" != "all" ]]; then
      log "  Tip: use SYN_CODER_GPU_LAYERS=auto (default) or free VRAM from other apps."
    fi
  fi
}

wait_for_server() {
  local url="http://${HOST}:${PORT}/health"
  local attempt started=$SECONDS
  local -a frames=('|' '/' '-' '\')
  if [[ ! -t 2 ]]; then
    log "Loading model; waiting for llama-server..."
  fi
  # Large models on a slow disk can take minutes to load.
  for attempt in $(seq 1 "${SYN_CODER_SERVER_START_TIMEOUT:-300}"); do
    if [[ -t 2 ]]; then
      printf '\r\033[2KLoading model... %s %ss' "${frames[$(( (attempt - 1) % 4 ))]}" "$((SECONDS - started))" >&2
    fi
    if curl -fsS --max-time 2 "$url" >/dev/null 2>&1; then
      [[ -t 2 ]] && printf '\r\033[2K' >&2
      log "Local model server is ready at http://${HOST}:${PORT}"
      return 0
    fi
    if ! kill -0 "${SERVER_PID}" 2>/dev/null; then
      [[ -t 2 ]] && printf '\r\033[2K' >&2
      log "llama-server exited unexpectedly. Last log lines:"
      tail -n 40 "$SERVER_LOG" >&2 || true
      exit 1
    fi
    sleep 1
  done

  [[ -t 2 ]] && printf '\r\033[2K' >&2
  log "Timed out waiting for llama-server. See: $SERVER_LOG"
  tail -n 40 "$SERVER_LOG" >&2 || true
  exit 1
}

start_server() {
  local llama_server="${1:-}"
  if [[ -z "$llama_server" ]]; then
    llama_server="$(ensure_llama_server)"
  fi
  LLAMA_LIB_DIR="$(cd "$(dirname "$llama_server")" && pwd)"

  # Falcon's GGUF metadata advertises 2048 tokens. The model card raises that
  # to at most 4096 with --override-kv; older servers stay at the native cap.
  local falcon_override=0 help_text=""
  if [[ "$MODEL_PRESET" == falcon ]]; then
    help_text="$(LD_LIBRARY_PATH="${LLAMA_LIB_DIR}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$llama_server" --help 2>&1 || true)"
    if [[ "$help_text" == *--override-kv* ]]; then
      falcon_override=1
    elif [[ "$CTX" =~ ^[0-9]+$ ]] && (( CTX > 2048 )); then
      log "This llama-server cannot raise Falcon's native 2048-token context; clamping."
      CTX=2048
    fi
  fi

  # Otherwise the health check below would pass against somebody else's server
  # while ours fails to bind, and the agent would talk to the wrong model.
  if curl -fsS --max-time 2 "http://${HOST}:${PORT}/health" >/dev/null 2>&1; then
    log "A server is already answering on ${HOST}:${PORT}."
    log "Set SYN_CODER_ATTACH=1 to use it, or choose another SYN_CODER_PORT."
    return 1
  fi

  local -a args=(
    --model "$MODEL_PATH"
    --alias "${SYN_CODER_MODEL:-$MODEL_ALIAS}"
    --host "$HOST"
    --port "$PORT"
    --ctx-size "$CTX"
    --n-gpu-layers "$GPU_LAYERS"
    --fit "$FIT"
    --parallel "$PARALLEL"
    --flash-attn "$FLASH_ATTN"
    --batch-size "$BATCH"
    --ubatch-size "$UBATCH"
    --cache-type-k "$CACHE_TYPE_K"
    --cache-type-v "$CACHE_TYPE_V"
    --jinja
  )
  if [[ "$falcon_override" == 1 ]]; then
    args+=(--override-kv "falcon.context_length=int:${CTX}")
  fi

  if [[ "${SYN_CODER_IDLE_TIMEOUT_SECS:-0}" != "0" ]]; then
    help_text="$(LD_LIBRARY_PATH="$LLAMA_LIB_DIR${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}" "$llama_server" --help 2>&1)"
    if [[ "$help_text" == *--sleep-idle-seconds* ]]; then
      args+=(--sleep-idle-seconds "$SYN_CODER_IDLE_TIMEOUT_SECS")
    else
      log "This runtime has no idle-sleep flag; upgrade or leave SYN_CODER_IDLE_TIMEOUT_SECS=0"; return 1
    fi
  fi

  if [[ -n "$THREADS" ]]; then
    args+=(--threads "$THREADS")
  fi

  if [[ "$MLOCK" == "1" || "$MLOCK" == "true" || "$MLOCK" == "yes" ]]; then
    args+=(--mlock)
  fi

  log "Starting llama-server with:"
  log "  binary : $llama_server"
  log "  model  : $MODEL_PATH"
  log "  listen : ${HOST}:${PORT}"
  log "  ctx    : $CTX"
  log "  gpu    : $GPU_LAYERS layers (fit=$FIT)"
  log "  parallel: $PARALLEL"
  log "  flash  : $FLASH_ATTN"
  log "  batch  : $BATCH / ubatch $UBATCH"
  log "  kv     : k=$CACHE_TYPE_K v=$CACHE_TYPE_V"
  if [[ "$MLOCK" == "1" || "$MLOCK" == "true" || "$MLOCK" == "yes" ]]; then
    log "  mlock  : enabled"
  fi
  log "  log    : $SERVER_LOG"

  # Vendored release builds keep shared libraries next to the binary.
  (
    export LD_LIBRARY_PATH="${LLAMA_LIB_DIR}${LD_LIBRARY_PATH:+:$LD_LIBRARY_PATH}"
    export DYLD_LIBRARY_PATH="${LLAMA_LIB_DIR}${DYLD_LIBRARY_PATH:+:$DYLD_LIBRARY_PATH}"
    exec "$llama_server" "${args[@]}"
  ) >"$SERVER_LOG" 2>&1 &
  SERVER_PID=$!
  wait_for_server
}

run_agent() {

  export SYN_CODER_BASE_URL="${SYN_CODER_BASE_URL:-http://${HOST}:${PORT}/v1}"
  export SYN_CODER_MODEL="${SYN_CODER_MODEL:-$MODEL_ALIAS}"
  export SYN_CODER_API_KEY="${SYN_CODER_API_KEY:-local}"
  # So the CLI budgets prompt size against the same context window as llama-server.
  export SYN_CODER_CTX="${CTX}"
  if [[ "$MODEL_PRESET" != custom && -n "$MODEL_TOOL_DIALECT" ]]; then
    export SYN_CODER_TOOL_DIALECT="$MODEL_TOOL_DIALECT"
  fi

  log
  log "Launching Syndicoder..."
  log "Endpoint: ${SYN_CODER_BASE_URL}"
  log "Model:    ${SYN_CODER_MODEL}"
  log "Context:  ${SYN_CODER_CTX}"
  log

  if [[ -n "${SYN_CODER_CLI:-}" ]]; then
    "$SYN_CODER_CLI" --workspace "$WORKSPACE" "$@"
  elif [[ -f "$ROOT/Cargo.toml" ]]; then
    # Cargo checks freshness cheaply; never launch an executable from older source.
    require_cmd cargo "Install a release bundle or Rust to build the CLI."
    cargo build --release --locked --manifest-path "$ROOT/Cargo.toml" --target-dir "$ROOT/target" || return
    "$ROOT/target/release/syn-coder" --workspace "$WORKSPACE" "$@"
  elif [[ -x "$ROOT/../../bin/syn-coder" ]]; then
    "$ROOT/../../bin/syn-coder" --workspace "$WORKSPACE" "$@"
  elif command -v syn-coder >/dev/null 2>&1; then
    syn-coder --workspace "$WORKSPACE" "$@"
  else
    log "Syndicoder binary not found. Install the release bundle or set SYN_CODER_CLI."; return 1
  fi
}

main() {
  print_banner
  prompt_cognicore_model
  log "Syndicoder startup"
  log "Model: ${MODEL_FILE} (preset ${MODEL_PRESET}; ${MODEL_REPO})"
  log "       Choose with SYN_CODER_MODEL_PRESET=qwen|gemma|phi|lucy|llama|falcon"
  log

  mkdir -p "$DATA_ROOT"
  log "Workspace: $WORKSPACE"
  log

  require_cmd curl "Install curl so the launcher can download dependencies and health-check the server."
  if ! command -v sha256sum >/dev/null 2>&1 && ! command -v shasum >/dev/null 2>&1; then
    log "Install sha256sum or shasum to verify artifacts"; return 1
  fi

  case "${1:-}" in
    --model-verify) verify_model; return ;;
    --model-install) download_model; return ;;
    --runtime-install) ensure_llama_server; return ;;
    --runtime-update)
      [[ -n "$LLAMA_RELEASE" ]] || { log "Set SYN_CODER_LLAMA_RELEASE to the explicit release to install."; return 1; }
      install_llama_server; return ;;
  esac

  if [[ "${SYN_CODER_ATTACH:-0}" == "1" ]]; then
    run_agent "$@"; return
  fi

  local llama_server
  llama_server="$(ensure_llama_server)"
  log "Using llama-server: $llama_server"
  log

  warn_if_root
  ensure_writable_log
  download_model
  warn_if_low_vram "$llama_server"
  start_server "$llama_server"
  if [[ "${1:-}" == "--runtime-start" ]]; then
    log "Runtime running in foreground; Ctrl+C stops it."
    wait "$SERVER_PID"
  else
    run_agent "$@"
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then main "$@"; fi
