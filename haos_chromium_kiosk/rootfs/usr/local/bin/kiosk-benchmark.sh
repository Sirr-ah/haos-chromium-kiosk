#!/usr/bin/env bash
# Lightweight resource benchmark helper for HAOS Chromium Kiosk.
# Reports total RSS memory (MB), process count, and CPU usage for Chromium and Xorg.

set -euo pipefail

SAMPLES="${1:-5}"
INTERVAL="${2:-2}"

printf 'Timestamp (UTC)      | DPMS | Procs | Chromium RSS (MB) | Xorg RSS (MB) | Total RSS (MB) | Total CPU (%%)\n'
printf '%s\n' '---------------------+------+-------+-------------------+---------------+----------------+--------------'

for (( i=1; i<=SAMPLES; i++ )); do
  ts="$(date -u '+%Y-%m-%dT%H:%M:%SZ')"
  dpms="on"
  if [[ -r /run/kiosk/dpms_state ]]; then
    dpms="$(tr -d '[:space:]' < /run/kiosk/dpms_state 2>/dev/null || echo on)"
  fi

  # Single ps invocation for minimal overhead
  read -r procs chr_mb xorg_mb total_mb total_cpu < <(
    ps -eo comm=,rss=,%cpu= | awk '
      /chromium|chrome/ { chr_kb += $2; cpu += $3; cnt++ }
      /^Xorg$/          { xorg_kb += $2; cpu += $3; cnt++ }
      /^openbox$/       { xorg_kb += $2; cpu += $3; cnt++ }
      END {
        printf "%d %.1f %.1f %.1f %.1f\n", cnt+0, chr_kb/1024.0, xorg_kb/1024.0, (chr_kb+xorg_kb)/1024.0, cpu+0.0
      }'
  )

  printf '%-20s | %-4s | %5d | %17s | %13s | %14s | %13s\n' \
    "${ts}" "${dpms}" "${procs}" "${chr_mb}" "${xorg_mb}" "${total_mb}" "${total_cpu}"

  if [[ "${i}" -lt "${SAMPLES}" ]]; then
    sleep "${INTERVAL}"
  fi
done
