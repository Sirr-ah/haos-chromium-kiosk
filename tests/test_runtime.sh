#!/usr/bin/env bash
# Automated runtime tests for HAOS Chromium Kiosk:
#   1. Shared library unit tests (night-time window, bounded backoff, lock cleanup)
#   2. Startup and graceful SIGTERM shutdown test
#   3. Browser crash recovery + automatic GPU-to-software fallback test
#   4. Home Assistant connectivity loss & automatic reconnection test
#
# Runs on Linux (CI or inside the built container) without requiring a physical GPU or Xorg.

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO_ROOT="$(cd "${SCRIPT_DIR}/.." && pwd)"
ROOTFS_DIR="${REPO_ROOT}/haos_chromium_kiosk/rootfs"

if [[ -f /usr/local/lib/kiosk-common.sh ]]; then
  COMMON_LIB="/usr/local/lib/kiosk-common.sh"
  BROWSER_SCRIPT="/usr/local/bin/kiosk-browser.sh"
else
  COMMON_LIB="${ROOTFS_DIR}/usr/local/lib/kiosk-common.sh"
  BROWSER_SCRIPT="${ROOTFS_DIR}/usr/local/bin/kiosk-browser.sh"
fi

TEST_TMP="$(mktemp -d)"
MOCK_BIN="${TEST_TMP}/bin"
MOCK_SERVER_PID=""
mkdir -p "${MOCK_BIN}" "${TEST_TMP}/run" "${TEST_TMP}/profile" "${TEST_TMP}/cache"

cleanup_all() {
  if [[ -n "${MOCK_SERVER_PID}" ]] && kill -0 "${MOCK_SERVER_PID}" 2>/dev/null; then
    kill -TERM "${MOCK_SERVER_PID}" 2>/dev/null || true
    wait "${MOCK_SERVER_PID}" 2>/dev/null || true
  fi
  rm -rf "${TEST_TMP}"
}
trap cleanup_all EXIT

assert_eq() {
  local expected="$1"
  local actual="$2"
  local msg="$3"
  if [[ "${expected}" != "${actual}" ]]; then
    printf 'FAIL: %s (expected=%s, actual=%s)\n' "${msg}" "${expected}" "${actual}" >&2
    exit 1
  fi
}

echo "=== 1. Unit tests: kiosk-common.sh ==="
# shellcheck source=/dev/null
source "${COMMON_LIB}"

# Night-time window tests (overnight and same-day)
is_night_time "23:30" "22:00" "07:00" || { echo "FAIL: 23:30 should be night"; exit 1; }
is_night_time "06:59" "22:00" "07:00" || { echo "FAIL: 06:59 should be night"; exit 1; }
if is_night_time "07:00" "22:00" "07:00"; then echo "FAIL: 07:00 should be day"; exit 1; fi
if is_night_time "14:00" "22:00" "07:00"; then echo "FAIL: 14:00 should be day"; exit 1; fi
is_night_time "02:00" "01:00" "05:00" || { echo "FAIL: 02:00 should be night in 01:00-05:00"; exit 1; }

# Bounded exponential backoff tests
assert_eq "2"  "$(compute_backoff_seconds 1 60)" "backoff attempt 1"
assert_eq "4"  "$(compute_backoff_seconds 2 60)" "backoff attempt 2"
assert_eq "8"  "$(compute_backoff_seconds 3 60)" "backoff attempt 3"
assert_eq "16" "$(compute_backoff_seconds 4 60)" "backoff attempt 4"
assert_eq "32" "$(compute_backoff_seconds 5 60)" "backoff attempt 5"
assert_eq "60" "$(compute_backoff_seconds 6 60)" "backoff attempt 6 capped"
assert_eq "60" "$(compute_backoff_seconds 12 60)" "backoff attempt 12 capped"

# Stale lock cleanup test
touch "${TEST_TMP}/profile/SingletonLock" "${TEST_TMP}/profile/SingletonCookie"
cleanup_chromium_locks "${TEST_TMP}/profile"
[[ ! -e "${TEST_TMP}/profile/SingletonLock" ]] || { echo "FAIL: SingletonLock not removed"; exit 1; }
[[ ! -e "${TEST_TMP}/profile/SingletonCookie" ]] || { echo "FAIL: SingletonCookie not removed"; exit 1; }

echo "PASS: Unit tests succeeded."

# Create mock xset and glxinfo for headless CI testing
cat > "${MOCK_BIN}/xset" <<'EOF'
#!/usr/bin/env bash
echo "Monitor is On"
exit 0
EOF
chmod +x "${MOCK_BIN}/xset"

cat > "${MOCK_BIN}/glxinfo" <<'EOF'
#!/usr/bin/env bash
echo "direct rendering: Yes"
echo "OpenGL renderer string: Mesa Intel(R) HD Graphics 5500 (BDW GT2)"
exit 0
EOF
chmod +x "${MOCK_BIN}/glxinfo"

# Helper to simulate Home Assistant reachability:
# Uses a real local HTTP server when python3 is available (host CI),
# or a state-file-driven mock curl when running inside the minimal container (which omits Python).
MOCK_PORT=18123
MOCK_HA_STATE_FILE="${TEST_TMP}/ha_online"
USE_MOCK_CURL=0

if ! command -v python3 >/dev/null 2>&1; then
  USE_MOCK_CURL=1
  cat > "${MOCK_BIN}/curl" <<EOF
#!/usr/bin/env bash
if [[ -f "${MOCK_HA_STATE_FILE}" ]]; then
  printf '200'
  exit 0
else
  printf '000'
  exit 7
fi
EOF
  chmod +x "${MOCK_BIN}/curl"
fi

start_mock_ha() {
  if [[ "${USE_MOCK_CURL}" -eq 1 ]]; then
    touch "${MOCK_HA_STATE_FILE}"
    return 0
  fi
  python3 -m http.server "${MOCK_PORT}" --bind 127.0.0.1 --directory "${TEST_TMP}" >/dev/null 2>&1 &
  MOCK_SERVER_PID=$!
  for _ in $(seq 1 20); do
    if curl -s -o /dev/null "http://127.0.0.1:${MOCK_PORT}/"; then
      return 0
    fi
    sleep 0.2
  done
  echo "FAIL: Mock HA HTTP server did not start" >&2
  exit 1
}

stop_mock_ha() {
  if [[ "${USE_MOCK_CURL}" -eq 1 ]]; then
    rm -f "${MOCK_HA_STATE_FILE}"
    return 0
  fi
  if [[ -n "${MOCK_SERVER_PID}" ]] && kill -0 "${MOCK_SERVER_PID}" 2>/dev/null; then
    kill -TERM "${MOCK_SERVER_PID}" 2>/dev/null || true
    wait "${MOCK_SERVER_PID}" 2>/dev/null || true
  fi
  MOCK_SERVER_PID=""
}

echo "=== 2. Startup and graceful shutdown test ==="
LAUNCH_LOG="${TEST_TMP}/launches_startup.log"
cat > "${MOCK_BIN}/mock-chromium-stay" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${LAUNCH_LOG}"
trap 'exit 0' SIGTERM SIGINT
while true; do sleep 0.5; done
EOF
chmod +x "${MOCK_BIN}/mock-chromium-stay"

start_mock_ha

PATH="${MOCK_BIN}:${PATH}" \
KIOSK_RUN_DIR="${TEST_TMP}/run" \
KIOSK_ENV_FILE="${TEST_TMP}/run/no-env" \
KIOSK_PROFILE_DIR="${TEST_TMP}/profile" \
KIOSK_CACHE_DIR="${TEST_TMP}/cache" \
KIOSK_USER="$(id -un)" \
CHROMIUM_BIN="${MOCK_BIN}/mock-chromium-stay" \
DASHBOARD_URL="http://127.0.0.1:${MOCK_PORT}/" \
HARDWARE_ACCELERATION="disabled" \
HEALTH_CHECK_INTERVAL_AWAKE=2 \
bash "${BROWSER_SCRIPT}" &
SUP_PID=$!

for _ in $(seq 1 30); do
  [[ -s "${LAUNCH_LOG}" ]] && break
  sleep 0.2
done

if [[ ! -s "${LAUNCH_LOG}" ]]; then
  echo "FAIL: Chromium was not launched on startup" >&2
  kill -KILL "${SUP_PID}" 2>/dev/null || true
  exit 1
fi

FIRST_ARGS="$(head -n 1 "${LAUNCH_LOG}")"
[[ "${FIRST_ARGS}" == *"--kiosk"* ]] || { echo "FAIL: missing --kiosk flag"; exit 1; }
[[ "${FIRST_ARGS}" == *"--disable-dev-shm-usage"* ]] || { echo "FAIL: missing --disable-dev-shm-usage flag"; exit 1; }
[[ "${FIRST_ARGS}" == *"http://127.0.0.1:${MOCK_PORT}/"* ]] || { echo "FAIL: missing dashboard URL"; exit 1; }
[[ "${FIRST_ARGS}" != *"--no-sandbox"* ]] || { echo "FAIL: --no-sandbox must not be passed"; exit 1; }
[[ "${FIRST_ARGS}" != *"--ignore-certificate-errors"* ]] || { echo "FAIL: --ignore-certificate-errors must not be passed"; exit 1; }
[[ "${FIRST_ARGS}" != *"--remote-debugging-port"* ]] || { echo "FAIL: --remote-debugging-port must not be passed"; exit 1; }

# Graceful shutdown
kill -TERM "${SUP_PID}"
wait "${SUP_PID}"
echo "PASS: Startup and graceful SIGTERM shutdown succeeded."

echo "=== 3. Browser crash recovery & automatic GPU-to-software fallback test ==="
CRASH_LOG="${TEST_TMP}/launches_crash.log"
CRASH_COUNT_FILE="${TEST_TMP}/crash_count"
mkdir -p "${TEST_TMP}/dri"
touch "${TEST_TMP}/dri/card0"
echo "0" > "${CRASH_COUNT_FILE}"

cat > "${MOCK_BIN}/mock-chromium-crash" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${CRASH_LOG}"
cnt=\$(cat "${CRASH_COUNT_FILE}")
cnt=\$(( cnt + 1 ))
echo "\${cnt}" > "${CRASH_COUNT_FILE}"
if [[ "\${cnt}" -le 2 ]]; then
  exit 1
fi
trap 'exit 0' SIGTERM SIGINT
while true; do sleep 0.5; done
EOF
chmod +x "${MOCK_BIN}/mock-chromium-crash"

# Simulate GPU mode enabled via fake DRI dir + mock glxinfo -> verify genuine GPU->software fallback
PATH="${MOCK_BIN}:${PATH}" \
KIOSK_RUN_DIR="${TEST_TMP}/run" \
KIOSK_ENV_FILE="${TEST_TMP}/run/no-env" \
KIOSK_PROFILE_DIR="${TEST_TMP}/profile" \
KIOSK_CACHE_DIR="${TEST_TMP}/cache" \
KIOSK_DRI_DIR="${TEST_TMP}/dri" \
KIOSK_USER="$(id -un)" \
CHROMIUM_BIN="${MOCK_BIN}/mock-chromium-crash" \
DASHBOARD_URL="http://127.0.0.1:${MOCK_PORT}/" \
HARDWARE_ACCELERATION="auto" \
RAPID_CRASH_GPU_FALLBACK_LIMIT=2 \
HEALTH_CHECK_INTERVAL_AWAKE=2 \
bash "${BROWSER_SCRIPT}" &
SUP_PID=$!

# Wait for 3 launches (2 crashes with 2s + 4s backoff, then stable 3rd launch)
for _ in $(seq 1 60); do
  if [[ -f "${CRASH_LOG}" ]] && [[ "$(wc -l < "${CRASH_LOG}")" -ge 3 ]]; then
    break
  fi
  sleep 0.5
done

kill -TERM "${SUP_PID}" 2>/dev/null || true
wait "${SUP_PID}" 2>/dev/null || true

LAUNCH_LINES="$(wc -l < "${CRASH_LOG}")"
if [[ "${LAUNCH_LINES}" -lt 3 ]]; then
  echo "FAIL: Expected >=3 Chromium launches after crashes, got ${LAUNCH_LINES}" >&2
  exit 1
fi

FIRST_GPU_ARGS="$(sed -n '1p' "${CRASH_LOG}")"
[[ "${FIRST_GPU_ARGS}" == *"--use-angle=gl"* ]] || { echo "FAIL: Expected GPU mode on 1st launch, got: ${FIRST_GPU_ARGS}"; exit 1; }
FEATURE_COUNT="$(printf '%s' "${FIRST_GPU_ARGS}" | grep -o -- '--enable-features=' | wc -l | tr -d ' ')"
assert_eq "1" "${FEATURE_COUNT}" "single merged --enable-features flag in GPU + dark mode"

THIRD_ARGS="$(sed -n '3p' "${CRASH_LOG}")"
[[ "${THIRD_ARGS}" == *"--disable-gpu"* ]] || { echo "FAIL: Expected software rendering fallback on 3rd launch"; exit 1; }
[[ "${THIRD_ARGS}" == *"--use-angle=swiftshader"* ]] || { echo "FAIL: Expected SwiftShader on 3rd launch"; exit 1; }
echo "PASS: Crash recovery with bounded backoff and genuine GPU->software fallback succeeded."

echo "=== 4. Home Assistant connectivity loss & auto-reconnection test ==="
stop_mock_ha
CONN_LOG="${TEST_TMP}/launches_conn.log"

cat > "${MOCK_BIN}/mock-chromium-conn" <<EOF
#!/usr/bin/env bash
printf '%s\n' "\$*" >> "${CONN_LOG}"
trap 'exit 0' SIGTERM SIGINT
while true; do sleep 0.5; done
EOF
chmod +x "${MOCK_BIN}/mock-chromium-conn"

PATH="${MOCK_BIN}:${PATH}" \
KIOSK_RUN_DIR="${TEST_TMP}/run" \
KIOSK_ENV_FILE="${TEST_TMP}/run/no-env" \
KIOSK_PROFILE_DIR="${TEST_TMP}/profile" \
KIOSK_CACHE_DIR="${TEST_TMP}/cache" \
KIOSK_USER="$(id -un)" \
CHROMIUM_BIN="${MOCK_BIN}/mock-chromium-conn" \
DASHBOARD_URL="http://127.0.0.1:${MOCK_PORT}/" \
HARDWARE_ACCELERATION="disabled" \
HEALTH_CHECK_INTERVAL_AWAKE=1 \
HEALTH_FAIL_THRESHOLD=2 \
bash "${BROWSER_SCRIPT}" &
SUP_PID=$!

# Step A: HA is down -> must launch reconnecting.html
for _ in $(seq 1 30); do
  [[ -s "${CONN_LOG}" ]] && break
  sleep 0.2
done
LINE1="$(sed -n '1p' "${CONN_LOG}")"
[[ "${LINE1}" == *"reconnecting.html"* ]] || { echo "FAIL: Expected reconnecting.html when HA offline, got: ${LINE1}"; exit 1; }

# Step B: Bring HA online -> must switch automatically to dashboard_url
start_mock_ha
for _ in $(seq 1 30); do
  [[ "$(wc -l < "${CONN_LOG}")" -ge 2 ]] && break
  sleep 0.3
done
LINE2="$(sed -n '2p' "${CONN_LOG}")"
[[ "${LINE2}" == *"http://127.0.0.1:${MOCK_PORT}/"* ]] || { echo "FAIL: Expected dashboard URL after HA recovery, got: ${LINE2}"; exit 1; }

# Step C: Take HA offline again -> must switch back to reconnecting.html after threshold
stop_mock_ha
for _ in $(seq 1 40); do
  [[ "$(wc -l < "${CONN_LOG}")" -ge 3 ]] && break
  sleep 0.3
done
LINE3="$(sed -n '3p' "${CONN_LOG}")"
[[ "${LINE3}" == *"reconnecting.html"* ]] || { echo "FAIL: Expected reconnecting.html after HA loss, got: ${LINE3}"; exit 1; }

kill -TERM "${SUP_PID}" 2>/dev/null || true
wait "${SUP_PID}" 2>/dev/null || true

echo "PASS: Connectivity loss and automatic reconnection test succeeded."
echo "ALL RUNTIME TESTS PASSED!"
