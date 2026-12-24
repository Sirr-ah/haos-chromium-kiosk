#!/usr/bin/env bash
# Shared library for HAOS Chromium Kiosk scripts.
# Designed for Bash 5+, ShellCheck-clean, zero external framework dependencies.

set -euo pipefail

KIOSK_RUN_DIR="${KIOSK_RUN_DIR:-/run/kiosk}"
KIOSK_ENV_FILE="${KIOSK_ENV_FILE:-${KIOSK_RUN_DIR}/env}"
KIOSK_DPMS_STATE_FILE="${KIOSK_DPMS_STATE_FILE:-${KIOSK_RUN_DIR}/dpms_state}"
KIOSK_PROFILE_DIR="${KIOSK_PROFILE_DIR:-/data/chromium-profile}"
KIOSK_CACHE_DIR="${KIOSK_CACHE_DIR:-/tmp/chromium-cache}"
KIOSK_DRI_DIR="${KIOSK_DRI_DIR:-/dev/dri}"
KIOSK_RECONNECT_URL="${KIOSK_RECONNECT_URL:-file:///usr/local/share/kiosk/reconnecting.html}"

LOG_LEVEL="${LOG_LEVEL:-info}"

_log_level_num() {
  case "${1:-info}" in
    debug) echo 0 ;;
    info) echo 1 ;;
    warning|warn) echo 2 ;;
    error) echo 3 ;;
    *) echo 1 ;;
  esac
}

_log() {
  local level="$1"
  shift
  local current_num target_num
  current_num="$(_log_level_num "${LOG_LEVEL}")"
  target_num="$(_log_level_num "${level}")"
  if [[ "${target_num}" -ge "${current_num}" ]]; then
    printf '[%s] [%s] %s\n' "$(date -u '+%Y-%m-%dT%H:%M:%SZ')" "${level^^}" "$*" >&2
  fi
}

log_debug() { _log debug "$@"; }
log_info()  { _log info "$@"; }
log_warn()  { _log warning "$@"; }
log_error() { _log error "$@"; }

# Safely load KEY=VALUE runtime configuration without eval.
load_kiosk_env() {
  local env_file="${1:-${KIOSK_ENV_FILE}}"
  if [[ ! -f "${env_file}" ]]; then
    return 0
  fi
  local line key val
  while IFS= read -r line || [[ -n "${line}" ]]; do
    [[ -z "${line}" || "${line}" == \#* ]] && continue
    if [[ "${line}" =~ ^([A-Z0-9_]+)=(.*)$ ]]; then
      key="${BASH_REMATCH[1]}"
      val="${BASH_REMATCH[2]}"
      # Strip optional surrounding single quotes
      if [[ "${val}" =~ ^\'(.*)\'$ ]]; then
        val="${BASH_REMATCH[1]}"
      fi
      export "${key}=${val}"
    fi
  done < "${env_file}"
}

# Convert HH:MM into minutes since midnight (0..1439).
hhmm_to_minutes() {
  local hhmm="$1"
  local hh mm
  IFS=':' read -r hh mm <<< "${hhmm}"
  echo $(( 10#${hh} * 60 + 10#${mm} ))
}

# Return 0 if current_hhmm falls inside [start_hhmm, end_hhmm) (supports overnight spans).
is_night_time() {
  local current_hhmm="$1"
  local start_hhmm="$2"
  local end_hhmm="$3"
  local now_m start_m end_m
  now_m="$(hhmm_to_minutes "${current_hhmm}")"
  start_m="$(hhmm_to_minutes "${start_hhmm}")"
  end_m="$(hhmm_to_minutes "${end_hhmm}")"

  if [[ "${start_m}" -eq "${end_m}" ]]; then
    return 1
  elif [[ "${start_m}" -lt "${end_m}" ]]; then
    [[ "${now_m}" -ge "${start_m}" && "${now_m}" -lt "${end_m}" ]]
  else
    [[ "${now_m}" -ge "${start_m}" || "${now_m}" -lt "${end_m}" ]]
  fi
}

# Bounded exponential backoff: 2, 4, 8, 16, 32, capped at 60 seconds.
compute_backoff_seconds() {
  local attempt="${1:-1}"
  local max_backoff="${2:-60}"
  if [[ "${attempt}" -lt 1 ]]; then
    attempt=1
  fi
  if [[ "${attempt}" -gt 6 ]]; then
    echo "${max_backoff}"
    return 0
  fi
  local delay=$(( 1 << attempt ))
  if [[ "${delay}" -gt "${max_backoff}" ]]; then
    delay="${max_backoff}"
  fi
  echo "${delay}"
}

# Check whether Home Assistant is reachable with full TLS certificate validation.
# Accepts HTTP 2xx, 3xx, 401, and 403 as "server is up" (HA may redirect or require auth).
check_ha_reachable() {
  local url="$1"
  local timeout="${2:-5}"
  local http_code
  http_code="$(curl \
    --silent \
    --output /dev/null \
    --write-out '%{http_code}' \
    --connect-timeout 3 \
    --max-time "${timeout}" \
    --location \
    --max-redirs 3 \
    "${url}" 2>/dev/null || echo "000")"

  case "${http_code}" in
    2??|3??|401|403)
      return 0
      ;;
    *)
      return 1
      ;;
  esac
}

# Read current DPMS state exported by display-manager ("on" or "off").
get_dpms_state() {
  if [[ -r "${KIOSK_DPMS_STATE_FILE}" ]]; then
    local state
    state="$(tr -d '[:space:]' < "${KIOSK_DPMS_STATE_FILE}" 2>/dev/null || echo "on")"
    if [[ "${state}" == "off" ]]; then
      echo "off"
      return 0
    fi
  fi
  echo "on"
}

# Clean stale Chromium profile lock files left behind after unexpected power loss.
cleanup_chromium_locks() {
  local profile_dir="${1:-${KIOSK_PROFILE_DIR}}"
  local lock_file
  for lock_file in SingletonLock SingletonCookie SingletonSocket; do
    if [[ -e "${profile_dir}/${lock_file}" || -L "${profile_dir}/${lock_file}" ]]; then
      rm -f "${profile_dir}/${lock_file}"
      log_info "Removed stale Chromium lock file: ${lock_file}"
    fi
  done
}

# Detect Intel VA-API driver for Broadwell (HD 5500) and newer GPUs.
# Prefers i965 for Broadwell compatibility, falls back to iHD.
detect_vaapi_driver() {
  if ! command -v vainfo >/dev/null 2>&1; then
    echo ""
    return 0
  fi
  local drv
  for drv in i965 iHD; do
    if LIBVA_DRIVER_NAME="${drv}" vainfo --display drm >/dev/null 2>&1; then
      echo "${drv}"
      return 0
    fi
  done
  echo ""
}

# Detect whether hardware GPU rendering is available and usable.
# Outputs "gpu" or "software".
detect_gpu_mode() {
  local requested="${1:-auto}"
  if [[ "${requested}" == "disabled" ]]; then
    echo "software"
    return 0
  fi
  if [[ "${requested}" == "enabled" ]]; then
    echo "gpu"
    return 0
  fi

  # Auto-detect: require DRM card node and direct rendering support
  if ! compgen -G "${KIOSK_DRI_DIR}/card*" >/dev/null 2>&1; then
    log_warn "No ${KIOSK_DRI_DIR}/card* device found; falling back to software rendering."
    echo "software"
    return 0
  fi

  if command -v glxinfo >/dev/null 2>&1; then
    local glx_out
    glx_out="$(DISPLAY="${DISPLAY:-:0}" glxinfo -B 2>/dev/null || true)"
    if printf '%s\n' "${glx_out}" | grep -qi 'direct rendering: yes'; then
      if ! printf '%s\n' "${glx_out}" | grep -qiE 'llvmpipe|softpipe|swrast'; then
        echo "gpu"
        return 0
      fi
    fi
    log_warn "Hardware GLX direct rendering unavailable; falling back to software rendering."
    echo "software"
    return 0
  fi

  # DRM device present and glxinfo unavailable: optimistically use GPU (watchdog can fallback)
  echo "gpu"
}
