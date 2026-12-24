# HAOS Chromium Kiosk

Turn your Home Assistant OS host's attached display into a fast, secure, fullscreen smart home control panel powered by Chromium.

## Quick Start

1. Install **HAOS Chromium Kiosk** and enable **Start on boot**.
2. Leave `dashboard_url` at the default `http://homeassistant:8123` (or point it to a specific dashboard path such as `http://homeassistant:8123/lovelace/wall-panel`).
3. Start the app.
4. On the physical screen, log in once to Home Assistant. We recommend creating a dedicated **non-admin** Home Assistant user account for the kiosk display. Your authenticated session is saved securely in `/data/chromium-profile`.

## Configuration Reference

- **`dashboard_url`** (`http://homeassistant:8123`): Target Home Assistant URL. Because the app runs on Supervisor's isolated network (without `host_network`), use `http://homeassistant:8123` or your LAN/HTTPS hostname rather than `localhost`.
- **`display_output`** (`auto`): Automatically selects the internal laptop panel (`eDP-*` / `LVDS-*`) or first connected monitor. Set an explicit XRandR output name (e.g., `DP-1`, `HDMI-1`) to lock output to an external monitor.
- **`display_timeout`** (`300`): Seconds of inactivity before turning off the display panel via DPMS. **Never suspends the Home Assistant OS host.** Press any key or touch the trackpad to wake. Set to `0` to keep the display on indefinitely.
- **`display_brightness`** (`80`): Display brightness percentage (`5`–`100`). Uses hardware backlight control (`/sys/class/backlight/*`) when available, falling back smoothly to XRandR brightness scaling.
- **`night_dimming`** (`false`), **`night_brightness`** (`25`), **`night_start`** (`22:00`), **`night_end`** (`07:00`): Optional automatic night-time dimming schedule.
- **`browser_zoom`** (`100`): Zoom / device scale percentage (`50`–`200`).
- **`hide_cursor`** (`true`): Hides the pointer after 2 seconds of inactivity; reappears immediately when you move the trackpad/mouse.
- **`hardware_acceleration`** (`auto`):
  - `auto`: Uses Intel/Mesa GPU compositing and VA-API video decode, automatically falling back to SwiftShader software rendering if GPU initialization fails or crashes repeatedly.
  - `enabled`: Forces GPU rendering.
  - `disabled`: Forces SwiftShader software rendering.
- **`dark_mode`** (`true`): Sets dark color-scheme preference in Chromium and on the offline reconnecting screen.
- **`auto_recovery`** (`true`): Automatically restarts Chromium with bounded exponential backoff (`2s`–`60s`) on crashes and displays a minimal reconnecting screen whenever Home Assistant is temporarily unavailable.
- **`log_level`** (`info`): Controls verbosity of kiosk logs (`debug`, `info`, `warning`, `error`).

## Security Notes

- Runs with **AppArmor enabled**, **no `full_access`**, and **no `host_network`**.
- Chromium runs as an unprivileged `kiosk` user with its **sandbox intact** and **strict TLS certificate validation enabled**.
- No passwords are stored in configuration, and no debugging ports or inbound network services are exposed.
- See `docs/SECURITY.md` in the repository for the full permission audit.

## Benchmarking Resource Usage

To measure real idle/active memory and CPU consumption on your host, run the bundled benchmark script inside the app container:

```bash
/usr/local/bin/kiosk-benchmark.sh 10 3
```
