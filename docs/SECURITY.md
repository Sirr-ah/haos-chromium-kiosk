# Security Architecture & Permission Audit

Because **HAOS Chromium Kiosk** runs directly on the Home Assistant OS host and drives the physical display and input devices, security is treated as a primary engineering constraint rather than an afterthought.

---

## 1. Least-Privilege Container Permissions

Every elevated permission in `haos_chromium_kiosk/config.yaml` is explicitly justified below. Permissions commonly requested by older HAOS kiosk forks (`full_access: true`, `host_network: true`, `host_dbus: true`, `SYS_RAWIO`, `apparmor: false`) are **intentionally omitted**.

| Setting in `config.yaml` | Value | Justification |
| :--- | :--- | :--- |
| `apparmor` | `true` | Keeps Home Assistant Supervisor's AppArmor confinement active. |
| `full_access` | `false` (omitted) | Avoids Docker `--privileged` mode and unrestricted host device access. |
| `host_network` | `false` (omitted) | Isolates container networking; reaches HA Core over Supervisor's internal DNS (`http://homeassistant:8123`) or configured LAN/HTTPS URL. |
| `homeassistant_api` / `hassio_api` / `docker_api` | `false` (omitted) | The kiosk requires zero Supervisor, Docker, or Home Assistant REST API tokens. |
| `video` | `true` | Maps `/dev/dri/*` and `/dev/fb*` so Xorg KMS and Intel HD Graphics 5500 Mesa/VA-API hardware acceleration work. |
| `udev` | `true` | Mounts host `/run/udev` **read-only** so `libinput` can enumerate the laptop's integrated keyboard, trackpad, and hotplugged USB peripherals. |
| `devices` | `/dev/dri/card0`, `/dev/dri/card1`, `/dev/dri/renderD128`, `/dev/fb0`, `/dev/tty0`, `/dev/tty1`, `/dev/tty7`, `/dev/input/mice`, `/dev/input/event0`–`event25` | Concrete device nodes required by Home Assistant Supervisor's udev cgroups mapper (directories such as `/dev/input` are ignored by Supervisor; non-existent nodes on a given host are safely skipped). |
| `privileged` | `SYS_ADMIN` | **Single scoped Linux capability** (not Docker `--privileged`). Validated against Supervisor's `Capabilities` enum. See Section 2 for the exact technical justification. |
| `ulimits` | `nofile: 65536` | Prevents Chromium multi-process sandbox FD exhaustion without elevating host limits. |

---

## 2. Explicit Justification for Unavoidable Elevated Capabilities

### `CAP_SYS_ADMIN`
`CAP_SYS_ADMIN` is the single unavoidable capability compromise on Home Assistant OS for two independent technical reasons:

1. **Preserving Chromium's Sandbox without Custom Seccomp Profiles:**  
   Chromium's Linux Layer-1 sandbox creates unprivileged user namespaces (`clone(CLONE_NEWUSER)` / `unshare`). Docker's default seccomp profile blocks `CLONE_NEWUSER` unless either a custom seccomp profile (`--security-opt seccomp=chrome.json`) is passed or `CAP_SYS_ADMIN` is present. Home Assistant Supervisor does **not** allow add-ons/apps to supply custom seccomp JSON profiles in `config.yaml`. Granting only `CAP_SYS_ADMIN` (while running Chromium as unprivileged UID `1000` `kiosk` and keeping `apparmor: true` and `full_access: false`) allows Chromium to run **with its full multi-process sandbox intact** rather than disabling it with `--no-sandbox`.
2. **Bare-Metal DRM Master / KMS Modesetting & VT Switching:**  
   Xorg requires DRM master (`drmSetMaster`) and console VT ioctls to acquire the physical display controller on bare-metal HAOS without mutating `/dev` on the host.

---

## 3. Browser & Session Hardening

- **Non-Root Browser Execution & Scoped X11 Access:** Chromium is launched directly via `setpriv --reuid=kiosk --regid=kiosk --init-groups` (UID `1000`, GID `1000`, `/usr/sbin/nologin`) with scoped X11 authorization (`xhost +SI:localuser:kiosk`). Only the S6 init script and Xorg touch root/VT setup.
- **Chromium Sandbox Preserved:** `--no-sandbox` and `--disable-setuid-sandbox` are **never** used (enforced by automated tests in `tests/validate_config.py`). `--disable-dev-shm-usage` is used to avoid renderer crashes on Docker's 64 MB `/dev/shm` without weakening sandboxing.
- **Strict TLS Certificate Validation:** Neither Chromium (`--ignore-certificate-errors` is forbidden) nor the `curl` health check (`-k`/`--insecure` is forbidden) ever disables certificate verification.
- **No Hardcoded Credentials:** Unlike older kiosk add-ons that store plaintext `ha_username` and `ha_password` in `config.yaml` and inject them via JavaScript, this app uses Home Assistant's native login flow. You authenticate once on the kiosk display (ideally with a dedicated, least-privilege Home Assistant dashboard user), and Chromium persists the session securely.
- **Protected Persistent Profile:** The browser profile resides in Home Assistant's persistent `/data/chromium-profile` directory with mode `0700` owned exclusively by `kiosk:kiosk`.
- **Zero Debugging Ports or Network Listeners:**
  - `--remote-debugging-port` is never enabled.
  - Xorg runs with `-nolisten tcp` (Unix domain socket only).
  - Developer Tools are disabled via managed policy (`DeveloperToolsAvailability: 2`).
  - No REST API, VNC server, or local HTTP server is exposed.
- **Telemetry & Background Services Disabled:** Enforced both via Chromium flags and `/etc/chromium/policies/managed/kiosk-policy.json` (Sync, Metrics, Crash Reporting, Background Mode, Cast/Media Router, Translate, Autofill, and Promotions disabled).

---

## 4. Upstream Reference Audit Summary

During design, the following upstream references were audited:

| Upstream Reference | Key Observations | Security Improvements in This App |
| :--- | :--- | :--- |
| `puterboy/HAOS-kiosk` | Pioneered local HAOS Xorg kiosk (Openbox + Luakit); stores HA username/password in config, uses Lua auto-login scripts, exposes a local REST API, and relies on broad hardware access. | Removed stored plaintext credentials; removed inbound REST API; replaced Luakit with modern sandboxed Chromium; avoided `full_access: true`. |
| `speedy3wk/haos-chromium-kiosk` | Uses Chromium with Intel VA-API and watchdogs; uses host networking and `SYS_ADMIN` with Chromium flags. | Removed `host_network: true`; runs Chromium as unprivileged non-root `kiosk` user; enforces managed enterprise policy JSON; adds automated CI security scanning (Trivy, Hadolint, ShellCheck) and explicit version-pinned `BUILD_FROM`. |
| `Welizard-bot/HAOS-kiosk` | Referenced as a fork/mirror context (not publicly reachable during audit). | Clean-room implementation with explicit MIT licensing and zero unaudited copied scripts. |

---

## 5. Supply Chain & Script Hygiene

- **Explicit, Version-Pinned Base Image:** `Dockerfile` sets `ARG BUILD_FROM=ghcr.io/home-assistant/base-debian:trixie-2026.11.1` so builds do not break on Home Assistant Supervisor 2026.4+ and do not drift unexpectedly.
- **Zero Unverified External Downloads:** All runtime packages are installed from official, GPG-signed Debian APT repositories with `--no-install-recommends`.
- **Safe Shell Practices:** All scripts use `set -euo pipefail`, quote all variable expansions, avoid `eval` when loading runtime configuration, and are gated by **ShellCheck** in CI.
- **Container Vulnerability Scanning:** CI runs **Trivy** on every built AMD64 image to catch High/Critical OS vulnerabilities before release.
