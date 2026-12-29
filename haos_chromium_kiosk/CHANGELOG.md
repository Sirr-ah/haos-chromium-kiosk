# Changelog

## 1.0.2

- Replaced private mount-namespace `unshare`/`mount` (blocked by HAOS default AppArmor profile) with a minimal multi-stage compiled `LD_PRELOAD` shim (`libno-tty0.so`) scoped exclusively to Xorg, returning `ENOENT` for `stat("/dev/tty0")` so Xorg skips `xf86OpenConsole()` cleanly while keeping AppArmor and HAOS Protection Mode enabled and leaving host `/dev/tty0` completely untouched.

## 1.0.1

- Fixed Xorg startup failure (`xf86OpenConsole: Cannot open virtual console 7 (Operation not permitted)`) under Home Assistant OS Protection Mode by removing `vt7 -keeptty` and masking `/dev/tty0` with `/dev/null` inside a private mount namespace (`unshare --mount --propagation private`), allowing Xorg to drive Intel KMS (`/dev/dri/card0`) directly without mutating host `/dev/tty0`.
- Added bounded restart delay (3s) in the `xorg` S6 finish hook to prevent log flooding if Xorg exits unexpectedly.

## 1.0.0

- Initial release of **HAOS Chromium Kiosk** for bare-metal Home Assistant OS (AMD64).
- Explicit, version-pinned Home Assistant Debian Trixie base image (`ghcr.io/home-assistant/base-debian:trixie-2026.11.1`) for Home Assistant Supervisor 2026.4+ compatibility.
- Minimal Xorg + Openbox display stack tuned for Intel HD Graphics 5500 (Broadwell) with Mesa OpenGL/ANGLE compositing, VA-API (`i965` / `iHD`) decode, and automatic SwiftShader software rendering fallback.
- Full display management: internal laptop & external monitor auto-detection, native resolution, DPMS sleep without host suspend, hardware backlight / XRandR brightness, optional night-time dimming, cursor auto-hide, zoom, and dark mode.
- Reliability & recovery: S6-Overlay v3 supervision, power-loss lock cleanup, bounded exponential backoff crash recovery, connectivity watchdog with self-contained reconnecting screen, and sleep-aware polling throttling.
- Security hardening: least-privilege permissions (`apparmor: true`, no `full_access`, no `host_network`), unprivileged `kiosk` browser user, Chromium sandbox and TLS validation preserved, managed Chromium policy disabling sync/telemetry/DevTools, zero debugging ports.
- Automated CI/CD: AMD64 builds, config/security validation, ShellCheck, Hadolint, Trivy container scanning, and runtime recovery tests.
