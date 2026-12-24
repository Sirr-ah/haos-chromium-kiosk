#!/usr/bin/env bash
# Display management daemon for HAOS Chromium Kiosk.
# Handles output auto-detection (internal laptop panel & external monitors),
# native resolution, DPMS timeout (without suspending the HAOS host),
# hardware backlight / XRandR brightness, night-time dimming, and cursor hiding.

set -euo pipefail

KIOSK_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../lib" && pwd)"
# shellcheck source=../lib/kiosk-common.sh
source "${KIOSK_LIB_DIR}/kiosk-common.sh"

load_kiosk_env

DISPLAY="${DISPLAY:-:0}"
export DISPLAY

DISPLAY_OUTPUT="${DISPLAY_OUTPUT:-auto}"
DISPLAY_TIMEOUT="${DISPLAY_TIMEOUT:-300}"
DISPLAY_BRIGHTNESS="${DISPLAY_BRIGHTNESS:-80}"
NIGHT_DIMMING="${NIGHT_DIMMING:-false}"
NIGHT_BRIGHTNESS="${NIGHT_BRIGHTNESS:-25}"
NIGHT_START="${NIGHT_START:-22:00}"
NIGHT_END="${NIGHT_END:-07:00}"
HIDE_CURSOR="${HIDE_CURSOR:-true}"

OPENBOX_PID=""
UNCLUTTER_PID=""
ACTIVE_OUTPUT=""
LAST_APPLIED_BRIGHTNESS=""
STOP_REQUESTED=0

cleanup() {
  STOP_REQUESTED=1
  log_info "Display manager shutting down..."
  if [[ -n "${UNCLUTTER_PID}" ]] && kill -0 "${UNCLUTTER_PID}" 2>/dev/null; then
    kill -TERM "${UNCLUTTER_PID}" 2>/dev/null || true
  fi
  if [[ -n "${OPENBOX_PID}" ]] && kill -0 "${OPENBOX_PID}" 2>/dev/null; then
    kill -TERM "${OPENBOX_PID}" 2>/dev/null || true
  fi
  wait 2>/dev/null || true
}

trap cleanup SIGTERM SIGINT

wait_for_xorg() {
  local attempts=0
  local max_attempts=60
  while [[ "${attempts}" -lt "${max_attempts}" && "${STOP_REQUESTED}" -eq 0 ]]; do
    if xset q >/dev/null 2>&1; then
      return 0
    fi
    attempts=$(( attempts + 1 ))
    sleep 0.5
  done
  log_error "Timed out waiting for Xorg on DISPLAY=${DISPLAY}."
  return 1
}

# Select display output:
# - Explicit user output if connected
# - When "auto": prefer internal laptop panel (eDP*, LVDS*), else first connected output
select_display_output() {
  local xrandr_out connected_outputs candidate
  xrandr_out="$(xrandr --query 2>/dev/null || true)"
  connected_outputs="$(printf '%s\n' "${xrandr_out}" | awk '$2 == "connected" {print $1}')"

  if [[ -z "${connected_outputs}" ]]; then
    echo ""
    return 0
  fi

  if [[ "${DISPLAY_OUTPUT}" != "auto" ]]; then
    if grep -qx "${DISPLAY_OUTPUT}" <<< "${connected_outputs}"; then
      echo "${DISPLAY_OUTPUT}"
      return 0
    fi
    log_warn "Configured display_output '${DISPLAY_OUTPUT}' is not connected; falling back to auto-detection."
  fi

  # Prefer internal laptop display (HP EliteBook 840 uses eDP-1 / eDP1)
  candidate="$(printf '%s\n' "${connected_outputs}" | grep -E '^(eDP|LVDS)' | head -n 1 || true)"
  if [[ -n "${candidate}" ]]; then
    echo "${candidate}"
    return 0
  fi

  # Otherwise choose first connected external monitor (DP-*, HDMI-*, VGA-*)
  printf '%s\n' "${connected_outputs}" | head -n 1
}

configure_output() {
  local target_output="$1"
  if [[ -z "${target_output}" ]]; then
    log_warn "No connected display outputs detected."
    return 1
  fi

  log_info "Configuring display output '${target_output}' at preferred native resolution."
  if ! xrandr --output "${target_output}" --auto --primary 2>/dev/null; then
    log_warn "xrandr failed to configure '${target_output}'."
    return 1
  fi

  # Disable other connected outputs only if user explicitly selected a specific output
  if [[ "${DISPLAY_OUTPUT}" != "auto" ]]; then
    local other
    while IFS= read -r other; do
      if [[ -n "${other}" && "${other}" != "${target_output}" ]]; then
        xrandr --output "${other}" --off 2>/dev/null || true
      fi
    done < <(xrandr --query 2>/dev/null | awk '$2 == "connected" {print $1}')
  fi

  ACTIVE_OUTPUT="${target_output}"
  return 0
}

configure_dpms() {
  if [[ "${DISPLAY_TIMEOUT}" -le 0 ]]; then
    log_info "Display timeout disabled (0s); keeping display awake indefinitely."
    xset s off 2>/dev/null || true
    xset s noblank 2>/dev/null || true
    xset -dpms 2>/dev/null || true
  else
    log_info "Configuring DPMS display timeout: ${DISPLAY_TIMEOUT}s (host will not suspend)."
    xset +dpms 2>/dev/null || true
    xset s "${DISPLAY_TIMEOUT}" "${DISPLAY_TIMEOUT}" 2>/dev/null || true
    xset dpms "${DISPLAY_TIMEOUT}" "${DISPLAY_TIMEOUT}" "${DISPLAY_TIMEOUT}" 2>/dev/null || true
  fi
}

# Find first writable hardware backlight sysfs directory (e.g., intel_backlight).
find_backlight_dir() {
  local bl_dir
  for bl_dir in /sys/class/backlight/*; do
    if [[ -d "${bl_dir}" && -r "${bl_dir}/max_brightness" && -w "${bl_dir}/brightness" ]]; then
      echo "${bl_dir}"
      return 0
    fi
  done
  echo ""
}

apply_brightness() {
  local percent="$1"
  local output="$2"

  if [[ "${percent}" -lt 5 ]]; then
    percent=5
  elif [[ "${percent}" -gt 100 ]]; then
    percent=100
  fi

  if [[ "${percent}" == "${LAST_APPLIED_BRIGHTNESS}" ]]; then
    return 0
  fi

  local bl_dir
  bl_dir="$(find_backlight_dir)"
  if [[ -n "${bl_dir}" ]]; then
    local max_val target_val
    max_val="$(cat "${bl_dir}/max_brightness" 2>/dev/null || echo 0)"
    if [[ "${max_val}" -gt 0 ]]; then
      target_val=$(( (max_val * percent + 50) / 100 ))
      if [[ "${target_val}" -lt 1 ]]; then
        target_val=1
      fi
      if printf '%s' "${target_val}" > "${bl_dir}/brightness" 2>/dev/null; then
        log_info "Applied hardware backlight brightness: ${percent}% (${target_val}/${max_val} via $(basename "${bl_dir}"))."
        LAST_APPLIED_BRIGHTNESS="${percent}"
        # Reset software gamma brightness to 1.0 when hardware backlight succeeds
        if [[ -n "${output}" ]]; then
          xrandr --output "${output}" --brightness 1.0 2>/dev/null || true
        fi
        return 0
      fi
    fi
  fi

  # Fallback: XRandR software brightness scaling (0.05..1.00)
  if [[ -n "${output}" ]]; then
    local xrandr_val
    xrandr_val="$(awk -v p="${percent}" 'BEGIN { printf "%.2f", p / 100.0 }')"
    if xrandr --output "${output}" --brightness "${xrandr_val}" 2>/dev/null; then
      log_info "Applied XRandR software brightness: ${percent}% (${xrandr_val}) on ${output}."
      LAST_APPLIED_BRIGHTNESS="${percent}"
      return 0
    fi
  fi

  log_warn "Unable to adjust display brightness (neither sysfs backlight nor XRandR succeeded)."
  return 1
}

update_dpms_state_file() {
  local xset_out state="on"
  xset_out="$(xset q 2>/dev/null || true)"
  if grep -qiE 'Monitor is (Off|Standby|Suspend)' <<< "${xset_out}"; then
    state="off"
  fi
  mkdir -p "${KIOSK_RUN_DIR}"
  printf '%s\n' "${state}" > "${KIOSK_DPMS_STATE_FILE}"
}

compute_target_brightness() {
  if [[ "${NIGHT_DIMMING}" == "true" ]]; then
    local now_hhmm
    now_hhmm="$(date '+%H:%M')"
    if is_night_time "${now_hhmm}" "${NIGHT_START}" "${NIGHT_END}"; then
      echo "${NIGHT_BRIGHTNESS}"
      return 0
    fi
  fi
  echo "${DISPLAY_BRIGHTNESS}"
}

main() {
  wait_for_xorg

  # Grant scoped local X11 access solely to the unprivileged 'kiosk' user
  if command -v xhost >/dev/null 2>&1; then
    xhost +SI:localuser:kiosk >/dev/null 2>&1 || log_warn "xhost +SI:localuser:kiosk returned non-zero."
  fi

  local selected
  selected="$(select_display_output)"
  if [[ -n "${selected}" ]]; then
    configure_output "${selected}" || true
  fi

  configure_dpms
  apply_brightness "$(compute_target_brightness)" "${ACTIVE_OUTPUT}" || true
  update_dpms_state_file

  # Launch minimal Openbox window manager (single borderless fullscreen window)
  openbox --config-file /etc/xdg/openbox/rc.xml &
  OPENBOX_PID=$!
  log_info "Started Openbox window manager (PID ${OPENBOX_PID})."

  # Launch cursor hider when requested (reappears automatically on trackpad/mouse movement)
  if [[ "${HIDE_CURSOR}" == "true" ]]; then
    unclutter-xfixes --timeout 2 --hide-on-touch &
    UNCLUTTER_PID=$!
    log_info "Started unclutter-xfixes cursor hider (PID ${UNCLUTTER_PID})."
  fi

  # Lightweight monitor loop: hotplug output check, night dimming, DPMS state export
  while [[ "${STOP_REQUESTED}" -eq 0 ]]; do
    sleep 30 &
    wait $! 2>/dev/null || true
    [[ "${STOP_REQUESTED}" -ne 0 ]] && break

    # Verify Openbox is still alive
    if [[ -n "${OPENBOX_PID}" ]] && ! kill -0 "${OPENBOX_PID}" 2>/dev/null; then
      log_warn "Openbox exited unexpectedly; restarting."
      openbox --config-file /etc/xdg/openbox/rc.xml &
      OPENBOX_PID=$!
    fi

    # Detect external monitor hotplug or display output change
    local current_out
    current_out="$(select_display_output)"
    if [[ -n "${current_out}" && "${current_out}" != "${ACTIVE_OUTPUT}" ]]; then
      log_info "Display output changed ('${ACTIVE_OUTPUT}' -> '${current_out}'); reconfiguring."
      LAST_APPLIED_BRIGHTNESS=""
      configure_output "${current_out}" || true
      configure_dpms
    fi

    # Update night-time dimming brightness if needed
    apply_brightness "$(compute_target_brightness)" "${ACTIVE_OUTPUT}" || true

    # Export DPMS power state so Chromium watchdog can throttle while display is asleep
    update_dpms_state_file
  done
}

if [[ "${BASH_SOURCE[0]}" == "${0}" ]]; then
  main "$@"
fi
