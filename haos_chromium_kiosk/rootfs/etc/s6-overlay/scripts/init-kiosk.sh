#!/usr/bin/with-contenv bashio
# shellcheck shell=bash
# One-shot S6-Overlay initialization script for HAOS Chromium Kiosk.
# Reads Home Assistant app options, secures persistent browser storage,
# aligns GPU device group permissions for the unprivileged 'kiosk' user,
# and cleans stale crash/power-loss lock files.

set -euo pipefail

KIOSK_RUN_DIR="/run/kiosk"
KIOSK_ENV_FILE="${KIOSK_RUN_DIR}/env"
KIOSK_PROFILE_DIR="/data/chromium-profile"
KIOSK_CACHE_DIR="/tmp/chromium-cache"

mkdir -p "${KIOSK_RUN_DIR}" "${KIOSK_RUN_DIR}/xdg" "/tmp/.X11-unix" "${KIOSK_PROFILE_DIR}" "${KIOSK_CACHE_DIR}"
chmod 1777 /tmp/.X11-unix
chmod 0700 "${KIOSK_RUN_DIR}/xdg" "${KIOSK_PROFILE_DIR}"

# Read validated Home Assistant options (strip any embedded CR/LF defensively)
clean_cfg() {
  bashio::config "$1" | tr -d '\r\n'
}

DASHBOARD_URL="$(clean_cfg 'dashboard_url')"
DISPLAY_OUTPUT="$(clean_cfg 'display_output')"
DISPLAY_TIMEOUT="$(clean_cfg 'display_timeout')"
DISPLAY_BRIGHTNESS="$(clean_cfg 'display_brightness')"
NIGHT_DIMMING="$(clean_cfg 'night_dimming')"
NIGHT_BRIGHTNESS="$(clean_cfg 'night_brightness')"
NIGHT_START="$(clean_cfg 'night_start')"
NIGHT_END="$(clean_cfg 'night_end')"
BROWSER_ZOOM="$(clean_cfg 'browser_zoom')"
HIDE_CURSOR="$(clean_cfg 'hide_cursor')"
HARDWARE_ACCELERATION="$(clean_cfg 'hardware_acceleration')"
DARK_MODE="$(clean_cfg 'dark_mode')"
AUTO_RECOVERY="$(clean_cfg 'auto_recovery')"
LOG_LEVEL="$(clean_cfg 'log_level')"

# Write runtime environment file (mode 0640, no secrets)
umask 0027
cat > "${KIOSK_ENV_FILE}" <<EOF
DASHBOARD_URL='${DASHBOARD_URL}'
DISPLAY_OUTPUT='${DISPLAY_OUTPUT}'
DISPLAY_TIMEOUT='${DISPLAY_TIMEOUT}'
DISPLAY_BRIGHTNESS='${DISPLAY_BRIGHTNESS}'
NIGHT_DIMMING='${NIGHT_DIMMING}'
NIGHT_BRIGHTNESS='${NIGHT_BRIGHTNESS}'
NIGHT_START='${NIGHT_START}'
NIGHT_END='${NIGHT_END}'
BROWSER_ZOOM='${BROWSER_ZOOM}'
HIDE_CURSOR='${HIDE_CURSOR}'
HARDWARE_ACCELERATION='${HARDWARE_ACCELERATION}'
DARK_MODE='${DARK_MODE}'
AUTO_RECOVERY='${AUTO_RECOVERY}'
LOG_LEVEL='${LOG_LEVEL}'
EOF
chmod 0640 "${KIOSK_ENV_FILE}"

# Dynamically align host GIDs for /dev/dri/* so non-root 'kiosk' user can access Intel GPU
if compgen -G "/dev/dri/*" >/dev/null 2>&1; then
  for dev in /dev/dri/card* /dev/dri/renderD*; do
    [[ -e "${dev}" ]] || continue
    dev_gid="$(stat -c '%g' "${dev}" 2>/dev/null || true)"
    if [[ -n "${dev_gid}" && "${dev_gid}" != "0" ]]; then
      existing_grp="$(getent group "${dev_gid}" | cut -d: -f1 || true)"
      if [[ -z "${existing_grp}" ]]; then
        existing_grp="hostdri_${dev_gid}"
        groupadd --gid "${dev_gid}" "${existing_grp}" 2>/dev/null || true
      fi
      usermod -aG "${existing_grp}" kiosk 2>/dev/null || true
    fi
  done
fi

# Secure persistent browser profile ownership and clean stale power-loss locks
chown -R kiosk:kiosk "${KIOSK_PROFILE_DIR}" "${KIOSK_CACHE_DIR}" "${KIOSK_RUN_DIR}/xdg"
for lock_file in SingletonLock SingletonCookie SingletonSocket; do
  rm -f "${KIOSK_PROFILE_DIR}/${lock_file}"
done

printf 'on\n' > "${KIOSK_RUN_DIR}/dpms_state"
bashio::log.info "HAOS Chromium Kiosk initialized (output=${DISPLAY_OUTPUT}, gpu=${HARDWARE_ACCELERATION}, timeout=${DISPLAY_TIMEOUT}s)."
