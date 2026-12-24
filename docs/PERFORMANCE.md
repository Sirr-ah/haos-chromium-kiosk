# Performance Optimization & Benchmarking

Home Assistant Core and its integrations are the primary workload on the host. This kiosk is engineered to deliver smooth 60 FPS dashboard rendering without noticeably degrading Home Assistant server performance.

---

## 1. Optimization Techniques Implemented

1. **Zero Desktop Environment Overhead:** Runs bare Xorg + minimal Openbox (~15–25 MB RSS combined) instead of GNOME, KDE, XFCE, or LXDE.
2. **Chromium Policy & Flag Trimming:**
   - Disables Sync, Telemetry, Metrics, Crash Reporting, Background Mode, Translate, Autofill, Spellcheck, Media Router/Cast mDNS discovery, Component Updates, and Network Prediction.
   - Preserves GPU compositing, CSS `backdrop-filter`, WebGL/2D canvas, and modern CSS animations so Bubble Card, Mushroom, and Card Mod render at full fidelity.
3. **Bounded Cache & Reduced Disk Wear:**
   - Disk cache is capped at **50 MB** (`--disk-cache-size=52428800`) and media cache at **32 MB** (`--media-cache-size=33554432`).
   - Cache lives in `/tmp/chromium-cache` (ephemeral), avoiding continuous SSD/eMMC writes while keeping authenticated session state in `/data/chromium-profile`.
4. **Sleep-Aware Polling Throttling:**
   - `display-manager` exports the current Xorg DPMS power state (`on` / `off`) to `/run/kiosk/dpms_state`.
   - While the display is asleep (`off`), `kiosk-browser.sh` automatically reduces Home Assistant health-check polling from every 10 seconds to every 60 seconds.
5. **Minimal Logging:**
   - Default `log_level: info` emits concise lifecycle events only.
   - Chromium runs with `--log-level=3` (fatal errors only) unless `log_level: debug` is enabled.
   - Xorg logs to `/tmp/Xorg.0.log` with `-verbose 1`.

---

## 2. Resource Targets & Benchmarking Methodology

- **Target:** Smooth 60 FPS animations where hardware permits; idle RSS memory ideally **< 500 MB** (measured honestly without breaking Chromium stability or disabling sandboxing).
- **Expected Profile on HP EliteBook 840 (8 GB RAM, i5-5300U, HD 5500):**
  - **Xorg + Openbox:** ~20–40 MB RSS, < 1% CPU idle.
  - **Chromium (idle dashboard, GPU compositing):** ~250–450 MB RSS depending on dashboard card count and camera streams; 1–4% CPU idle.
  - **Chromium (active navigation / Bubble Card animations):** ~350–550 MB RSS; 10–25% CPU transient bursts.

### Running the Built-In Benchmark Tool

From a Home Assistant SSH/Terminal session (or `docker exec` into the app container), run:

```bash
/usr/local/bin/kiosk-benchmark.sh 10 3
```

Arguments: `<samples>` (default `5`) and `<interval_seconds>` (default `2`).

Example output format:

```text
Timestamp (UTC)      | DPMS | Procs | Chromium RSS (MB) | Xorg RSS (MB) | Total RSS (MB) | Total CPU (%)
---------------------+------+-------+-------------------+---------------+----------------+--------------
2026-12-16T12:00:00Z | on   |     8 |             312.4 |          28.6 |          341.0 |           2.3
```

### Recommended Benchmark Procedure on Target Hardware

1. **Idle (Display On):** Leave your primary Home Assistant dashboard open untouched for 5 minutes, then run `/usr/local/bin/kiosk-benchmark.sh 10 5`.
2. **Active (Animations / Switching Views):** Navigate between dashboards, open Bubble Card popups, and toggle entities while running `/usr/local/bin/kiosk-benchmark.sh 10 2`.
3. **Asleep (DPMS Off):** Wait for `display_timeout` to blank the display, confirm `DPMS` column reports `off`, and run `/usr/local/bin/kiosk-benchmark.sh 5 10`.
4. **Host Impact Check:** Compare `ha host info` / Home Assistant Core CPU & memory graphs before and after enabling the kiosk.
