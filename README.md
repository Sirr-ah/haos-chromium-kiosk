# HAOS Chromium Kiosk

A lightweight, secure, hardware-accelerated Chromium kiosk app for **Home Assistant OS (AMD64)** that turns the host machine's physical display into a dedicated smart home control panel.

Designed and tuned for bare-metal Intel laptops and mini-PCs—specifically validated against the **HP EliteBook 840 (Intel Core i5-5300U, Intel HD Graphics 5500 Broadwell, 8 GB RAM)**—without degrading Home Assistant Core performance.

---

## Features

- **Modern Chromium Rendering:** Full support for Home Assistant dashboards, **Bubble Card**, **Mushroom**, **Card Mod**, `backdrop-filter`, CSS gradients, and smooth 60 FPS animations.
- **Intel Broadwell GPU Acceleration + Automatic Fallback:** Uses Mesa `crocus` OpenGL/ANGLE compositing and Intel VA-API (`i965` / `iHD`) with automatic SwiftShader software rendering fallback if GPU initialization fails.
- **Minimal Graphical Stack:** Bare Xorg + minimal Openbox window manager (no desktop environment, single borderless fullscreen window).
- **Display Management:**
  - Automatic internal laptop panel (`eDP-*` / `LVDS-*`) and external monitor (`DP-*` / `HDMI-*`) detection with native preferred resolution.
  - Configurable DPMS display timeout without suspending the Home Assistant OS host (wakes immediately on keyboard or trackpad input, or set `0` to stay awake indefinitely).
  - Hardware backlight control (`/sys/class/backlight/*`) with automatic XRandR brightness fallback and optional scheduled night-time dimming.
  - Configurable browser zoom, dark mode, and auto-hiding cursor.
- **Reliability & Recovery:**
  - Auto-starts on host boot and cleans stale Chromium locks after unexpected power loss.
  - Bounded exponential backoff crash recovery (`2s` → `60s`) with automatic GPU-to-software fallback on repeated rapid crashes.
  - Home Assistant connectivity watchdog with a minimal offline reconnecting screen and automatic reconnection.
  - Sleep-aware polling throttling when DPMS turns the display off.
- **Security-First Design:**
  - **No `full_access: true`**, **no `host_network: true`**, **AppArmor enabled**.
  - Runs Chromium as an unprivileged `kiosk` user (UID 1000) with **Chromium's sandbox intact** (never `--no-sandbox`).
  - **Strict TLS certificate validation** preserved everywhere.
  - **Zero hardcoded credentials**, zero debugging ports, zero inbound network services.
  - Explicit, version-pinned `ARG BUILD_FROM` compatible with Home Assistant Supervisor 2026.4+.

---

## Installation (Home Assistant App Store)

1. In Home Assistant, go to **Settings → Apps → App Store** (formerly *Add-ons → Add-on Store*).
2. Click the three-dots menu (**⋮**) in the top-right corner and select **Repositories**.
3. Add this repository URL:
   ```text
   https://github.com/Sirr-ah/haos-chromium-kiosk
   ```
4. Find **HAOS Chromium Kiosk**, click **Install**, review the configuration options, and click **Start**.
5. On first launch, sign in once on the physical display using a dedicated, least-privilege Home Assistant dashboard user. Your session is persisted securely in `/data/chromium-profile`.

---

## Configuration Options

| Option | Default | Description |
| :--- | :--- | :--- |
| `dashboard_url` | `http://homeassistant:8123` | Home Assistant URL to display (uses Supervisor internal DNS by default). |
| `display_output` | `auto` | XRandR output (`auto`, `eDP-1`, `DP-1`, `HDMI-1`, etc.). |
| `display_timeout` | `300` | Seconds before DPMS powers off the display (`0` = stay awake indefinitely). |
| `display_brightness` | `80` | Daytime display brightness percentage (`5`–`100`). |
| `night_dimming` | `false` | Enable scheduled night-time dimming. |
| `night_brightness` | `25` | Night-time display brightness percentage (`5`–`100`). |
| `night_start` | `22:00` | Local 24-hour time to begin night dimming. |
| `night_end` | `07:00` | Local 24-hour time to restore daytime brightness. |
| `browser_zoom` | `100` | Page zoom percentage (`50`–`200`). |
| `hide_cursor` | `true` | Hide cursor after 2 seconds of inactivity. |
| `hardware_acceleration` | `auto` | GPU rendering mode (`auto`, `enabled`, `disabled`). |
| `dark_mode` | `true` | Prefer dark color scheme in Chromium and reconnecting screen. |
| `auto_recovery` | `true` | Auto-restart on crash (bounded backoff) and auto-reconnect on HA outage. |
| `log_level` | `info` | Script log verbosity (`debug`, `info`, `warning`, `error`). |

---

## Documentation

- [In-App Documentation](haos_chromium_kiosk/DOCS.md)
- [Security Architecture & Permission Audit](docs/SECURITY.md)
- [Target Hardware Guide (HP EliteBook 840 / Intel HD 5500)](docs/HARDWARE.md)
- [Performance Optimization & Benchmarking](docs/PERFORMANCE.md)
- [Third-Party Notices & Attribution](NOTICE)

---

## Testing & CI

- **Config & Security Invariant Validation:** `python3 tests/validate_config.py`
- **Runtime Recovery Tests (Linux / Container):** `bash tests/test_runtime.sh`
- **GitHub Actions CI (`.github/workflows/ci.yml`):** Validates configs, runs ShellCheck & Hadolint, builds the AMD64 image without Supervisor `BUILD_FROM` injection, runs startup/crash/connectivity recovery tests inside the container, and scans with Trivy.
- **Versioned Releases (`.github/workflows/release.yml`):** Tagging `vX.Y.Z` builds, scans, and publishes prebuilt AMD64 images to GHCR (`ghcr.io/sirr-ah/haos-chromium-kiosk-amd64`).

---

## License

Licensed under the [MIT License](LICENSE). See [NOTICE](NOTICE) for upstream references and attribution.
