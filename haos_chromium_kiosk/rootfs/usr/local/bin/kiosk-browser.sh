#!/usr/bin/env bash
# Chromium kiosk supervisor for HAOS Chromium Kiosk.
# - Preserves Chromium sandboxing (runs as unprivileged 'kiosk' user, never --no-sandbox)
# - Preserves TLS certificate validation (never --ignore-certificate-errors)
# - Exposes zero debugging ports or inbound network services
# - Supports Intel Broadwell (HD 5500) GPU compositing + VA-API with automatic software fallback
# - Monitors Home Assistant connectivity, showing a minimal reconnecting screen when offline
# - Implements bounded exponential backoff crash recovery and sleep-aware polling

set -euo pipefail

KIOSK_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)"
# shellcheck source=../lib/kiosk-common.sh
source "${KIOSK_LIB_DIR}/kiosk-common.sh"

load_kiosk_env

DISPLAY="${DISPLAY:-:0}"
export DISPLAY

DASHBOARD_URL="${DASHBOARD_URL:-http://homeassistant:8123}"
BROWSER_ZOOM="${BROWSER_ZOOM:-100}"
HARDWARE_ACCELERATION="${HARDWARE_ACCELERATION:-auto}"
DARK_MODE="${DARK_MODE:-true}"
AUTO_RECOVERY="${AUTO_RECOVERY:-true}"

KIOSK_USER="${KIOSK_USER:-kiosk}"
CHROMIUM_BIN="${CHROMIUM_BIN:-/usr/bin/chromium}"
HEALTH_CHECK_INTERVAL_AWAKE="${HEALTH_CHECK_INTERVAL_AWAKE:-10}"
HEALTH_CHECK_INTERVAL_ASLEEP="${HEALTH_CHECK_INTERVAL_ASLEEP:-60}"
HEALTH_FAIL_THRESHOLD="${HEALTH_FAIL_THRESHOLD:-5}"
RAPID_CRASH_WINDOW_SEC="${RAPID_CRASH_WINDOW_SEC:-30}"
RAPID_CRASH_GPU_FALLBACK_LIMIT="${RAPID_CRASH_GPU_FALLBACK_LIMIT:-3}"
HEALTHY_RESET_SEC="${HEALTHY_RESET_SEC:-120}"

CHROMIUM_PID=""
STOP_REQUESTED=0
CURRENT_MODE="" # "dashboard" or "reconnecting"
EFFECTIVE_RENDER_MODE=""
VAAPI_DRIVER=""

stop_chromium() {
  if [[ -n "${CHROMIUM_PID}" ]] && kill -0 "${CHROMIUM_PID}" 2>/dev/null; then
    log_info "Stopping Chromium (PID ${CHROMIUM_PID})..."
    kill -TERM "${CHROMIUM_PID}" 2>/dev/null || true
    local waited=0
    while kill -0 "${CHROMIUM_PID}" 2>/dev/null && [[ "${waited}" -lt 20 ]]; do
      sleep 0.25
      waited=$(( waited + 1 ))
    done
    if kill -0 "${CHROMIUM_PID}" 2>/dev/null; then
      log_warn "Chromium did not exit after SIGTERM; sending SIGKILL."
      kill -KILL "${CHROMIUM_PID}" 2>/dev/null || true
    fi
    wait "${CHROMIUM_PID}" 2>/dev/null || true
  fi
  CHROMIUM_PID=""
}

cleanup() {
  STOP_REQUESTED=1
  log_info "Chromium kiosk supervisor shutting down..."
  stop_chromium
}

trap cleanup SIGTERM SIGINT

wait_for_xorg() {
  local attempts=0
  while [[ "${attempts}" -lt 60 && "${STOP_REQUESTED}" -eq 0 ]]; do
    if xset q >/dev/null 2>&1; then
      return 0
    fi
    attempts=$(( attempts + 1 ))
    sleep 0.5
  done
  log_error "Xorg display ${DISPLAY} did not become ready."
  return 1
}

build_chromium_args() {
  local target_url="$1"
  local render_mode="$2"
  local scale_factor
  scale_factor="$(awk -v z="${BROWSER_ZOOM}" 'BEGIN { printf "%.2f", z / 100.0 }')"

  CHROMIUM_ARGS=(
    "--kiosk"
    "--start-fullscreen"
    "--no-first-run"
    "--no-default-browser-check"
    "--disable-dev-shm-usage"
    "--disable-infobars"
    "--disable-session-crashed-bubble"
    "--disable-restore-session-state"
    "--disable-background-networking"
    "--disable-background-timer-throttling"
    "--disable-sync"
    "--disable-translate"
    "--disable-component-update"
    "--disable-domain-reliability"
    "--disable-breakpad"
    "--disable-crash-reporter"
    "--metrics-recording-only"
    "--no-pings"
    "--password-store=basic"
    "--use-mock-keychain"
    "--autoplay-policy=no-user-gesture-required"
    "--overscroll-history-navigation=0"
    "--disable-pinch"
    "--check-for-update-interval=31536000"
    "--user-data-dir=${KIOSK_PROFILE_DIR}"
    "--disk-cache-dir=${KIOSK_CACHE_DIR}"
    "--disk-cache-size=52428800"
    "--media-cache-size=33554432"
    "--force-device-scale-factor=${scale_factor}"
    "--ozone-platform=x11"
  )

  # Accumulate Chromium feature flags into a single --enable-features argument
  # (Chromium overwrites earlier --enable-features flags if passed multiple times).
  local enabled_features=()

  if [[ "${DARK_MODE}" == "true" ]]; then
    CHROMIUM_ARGS+=("--force-dark-mode")
    enabled_features+=("WebUIDarkMode")
  fi

  if [[ "${render_mode}" == "gpu" ]]; then
    CHROMIUM_ARGS+=(
      "--use-gl=angle"
      "--use-angle=gl"
      "--enable-gpu-rasterization"
      "--enable-zero-copy"
      "--ignore-gpu-blocklist"
    )
    enabled_features+=("VaapiVideoDecodeLinuxGL" "VaapiVideoDecoder")
  else
    CHROMIUM_ARGS+=(
      "--disable-gpu"
      "--use-gl=angle"
      "--use-angle=swiftshader"
      "--enable-unsafe-swiftshader"
    )
  fi

  if [[ "${#enabled_features[@]}" -gt 0 ]]; then
    local IFS=,
    CHROMIUM_ARGS+=("--enable-features=${enabled_features[*]}")
  fi

  # Reduce Chromium log verbosity to avoid disk/journal bloat
  case "${LOG_LEVEL}" in
    debug) CHROMIUM_ARGS+=("--enable-logging=stderr" "--v=1") ;;
    *)     CHROMIUM_ARGS+=("--log-level=3") ;;
  esac

  CHROMIUM_ARGS+=("${target_url}")
}

launch_chromium() {
  local target_url="$1"
  local render_mode="$2"

  cleanup_chromium_locks "${KIOSK_PROFILE_DIR}"

  mkdir -p "${KIOSK_CACHE_DIR}"
  if id -u "${KIOSK_USER}" >/dev/null 2>&1 && [[ "$(id -u)" -eq 0 ]]; then
    chown -R "${KIOSK_USER}:${KIOSK_USER}" "${KIOSK_CACHE_DIR}" 2>/dev/null || true
    chmod 0700 "${KIOSK_PROFILE_DIR}" 2>/dev/null || true
  fi

  build_chromium_args "${target_url}" "${render_mode}"

  local env_args=(
    "DISPLAY=${DISPLAY}"
    "HOME=/home/${KIOSK_USER}"
    "NO_AT_BRIDGE=1"
    "XDG_RUNTIME_DIR=${XDG_RUNTIME_DIR:-/run/kiosk/xdg}"
  )
  if [[ "${render_mode}" == "gpu" && -n "${VAAPI_DRIVER}" ]]; then
    env_args+=("LIBVA_DRIVER_NAME=${VAAPI_DRIVER}")
  fi

  log_info "Launching Chromium (${render_mode} rendering, zoom=${BROWSER_ZOOM}%, url=${target_url})."

  if [[ "$(id -u)" -eq 0 && "${KIOSK_USER}" != "root" ]] && id -u "${KIOSK_USER}" >/dev/null 2>&1; then
    setpriv --reuid="${KIOSK_USER}" --regid="${KIOSK_USER}" --init-groups -- \
      env "${env_args[@]}" "${CHROMIUM_BIN}" "${CHROMIUM_ARGS[@]}" &
  else
    env "${env_args[@]}" "${CHROMIUM_BIN}" "${CHROMIUM_ARGS[@]}" &
  fi
  CHROMIUM_PID=$!
}

sleep_interruptible() {
  local seconds="$1"
  local elapsed=0
  while [[ "${elapsed}" -lt "${seconds}" && "${STOP_REQUESTED}" -eq 0 ]]; do
    sleep 1
    elapsed=$(( elapsed + 1 ))
  done
}

main() {
  wait_for_xorg

  EFFECTIVE_RENDER_MODE="$(detect_gpu_mode "${HARDWARE_ACCELERATION}")"
  if [[ "${EFFECTIVE_RENDER_MODE}" == "gpu" ]]; then
    VAAPI_DRIVER="$(detect_vaapi_driver)"
    if [[ -n "${VAAPI_DRIVER}" ]]; then
      log_info "Hardware acceleration enabled (VA-API driver: ${VAAPI_DRIVER})."
    else
      log_info "Hardware GPU compositing enabled (VA-API decode unavailable; using OpenGL/ANGLE)."
    fi
  else
    log_info "Software rendering mode active (SwiftShader)."
  fi

  local crash_attempt=0
  local rapid_gpu_crashes=0
  local consecutive_ha_failures=0

  while [[ "${STOP_REQUESTED}" -eq 0 ]]; do
    local target_url
    if check_ha_reachable "${DASHBOARD_URL}"; then
      CURRENT_MODE="dashboard"
      target_url="${DASHBOARD_URL}"
      consecutive_ha_failures=0
    else
      CURRENT_MODE="reconnecting"
      target_url="${KIOSK_RECONNECT_URL}"
      log_warn "Home Assistant unreachable at ${DASHBOARD_URL}; showing reconnecting screen."
    fi

    local start_ts
    start_ts="$(date +%s)"
    launch_chromium "${target_url}" "${EFFECTIVE_RENDER_MODE}"

    # Supervise running Chromium and monitor Home Assistant connectivity
    local planned_switch=0
    while [[ "${STOP_REQUESTED}" -eq 0 ]] && kill -0 "${CHROMIUM_PID}" 2>/dev/null; do
      local poll_interval="${HEALTH_CHECK_INTERVAL_AWAKE}"
      if [[ "$(get_dpms_state)" == "off" ]]; then
        poll_interval="${HEALTH_CHECK_INTERVAL_ASLEEP}"
      fi

      local slept=0
      while [[ "${slept}" -lt "${poll_interval}" && "${STOP_REQUESTED}" -eq 0 ]]; do
        if ! kill -0 "${CHROMIUM_PID}" 2>/dev/null; then
          break
        fi
        sleep 1
        slept=$(( slept + 1 ))
      done

      [[ "${STOP_REQUESTED}" -ne 0 ]] && break
      kill -0 "${CHROMIUM_PID}" 2>/dev/null || break

      # Reset crash backoff once Chromium has remained healthy long enough
      local now_ts uptime_sec
      now_ts="$(date +%s)"
      uptime_sec=$(( now_ts - start_ts ))
      if [[ "${crash_attempt}" -gt 0 && "${uptime_sec}" -ge "${HEALTHY_RESET_SEC}" ]]; then
        log_info "Chromium stable for ${uptime_sec}s; resetting crash backoff counter."
        crash_attempt=0
        rapid_gpu_crashes=0
      fi

      if [[ "${AUTO_RECOVERY}" != "true" ]]; then
        continue
      fi

      if [[ "${CURRENT_MODE}" == "reconnecting" ]]; then
        if check_ha_reachable "${DASHBOARD_URL}"; then
          log_info "Home Assistant is reachable again; switching to dashboard."
          planned_switch=1
          stop_chromium
          break
        fi
      else
        if check_ha_reachable "${DASHBOARD_URL}"; then
          consecutive_ha_failures=0
        else
          consecutive_ha_failures=$(( consecutive_ha_failures + 1 ))
          log_warn "Home Assistant connectivity check failed (${consecutive_ha_failures}/${HEALTH_FAIL_THRESHOLD})."
          if [[ "${consecutive_ha_failures}" -ge "${HEALTH_FAIL_THRESHOLD}" ]]; then
            log_warn "Home Assistant unavailable; switching to reconnecting screen."
            planned_switch=1
            stop_chromium
            break
          fi
        fi
      fi
    done

    [[ "${STOP_REQUESTED}" -ne 0 ]] && break

    if [[ "${planned_switch}" -eq 1 ]]; then
      continue
    fi

    # Unexpected Chromium exit
    local exit_code=0
    wait "${CHROMIUM_PID}" 2>/dev/null || exit_code=$?
    CHROMIUM_PID=""

    local end_ts run_duration
    end_ts="$(date +%s)"
    run_duration=$(( end_ts - start_ts ))
    log_error "Chromium exited unexpectedly (code=${exit_code}, uptime=${run_duration}s)."

    if [[ "${AUTO_RECOVERY}" != "true" ]]; then
      log_warn "auto_recovery is disabled; not restarting Chromium."
      exit "${exit_code}"
    fi

    # Automatic software rendering fallback if GPU mode crashes repeatedly on startup
    if [[ "${HARDWARE_ACCELERATION}" == "auto" && "${EFFECTIVE_RENDER_MODE}" == "gpu" ]]; then
      if [[ "${run_duration}" -lt "${RAPID_CRASH_WINDOW_SEC}" ]]; then
        rapid_gpu_crashes=$(( rapid_gpu_crashes + 1 ))
        if [[ "${rapid_gpu_crashes}" -ge "${RAPID_CRASH_GPU_FALLBACK_LIMIT}" ]]; then
          log_warn "Detected ${rapid_gpu_crashes} rapid crashes in GPU mode; falling back to software rendering."
          EFFECTIVE_RENDER_MODE="software"
          VAAPI_DRIVER=""
          rapid_gpu_crashes=0
        fi
      else
        rapid_gpu_crashes=0
      fi
    fi

    crash_attempt=$(( crash_attempt + 1 ))
    local delay
    delay="$(compute_backoff_seconds "${crash_attempt}" 60)"
    log_info "Restarting Chromium in ${delay}s (attempt ${crash_attempt})..."
    sleep_interruptible "${delay}"
  done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
