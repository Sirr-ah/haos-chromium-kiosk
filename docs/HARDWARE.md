# Target Hardware Guide: HP EliteBook 840 (Intel Broadwell)

This app is tuned specifically for bare-metal **Home Assistant OS (AMD64)** running on an **HP EliteBook 840 G2** (and similar Intel Broadwell/Skylake laptops or mini-PCs):

- **CPU:** Intel Core i5-5300U (2 cores / 4 threads, Broadwell)
- **GPU:** Intel HD Graphics 5500 (Gen8 / Broadwell)
- **RAM:** 8 GB
- **Input:** Integrated laptop keyboard and Synaptics/PS2 trackpad (plus optional USB peripherals)
- **Display:** Integrated `eDP-1` panel (plus optional external DisplayPort / VGA monitors)

---

## 1. Intel HD Graphics 5500 (Broadwell) Acceleration

Broadwell (Gen8) sits at the transition point between Intel's classic `i965` VA-API driver and the newer `iHD` (`intel-media-va-driver`) driver:

- **OpenGL / Compositing:** Handled by Mesa's `crocus` Gallium driver (`libgl1-mesa-dri`, `libglx-mesa0`) paired with Xorg's `modesetting` DDX (`AccelMethod "glamor"`, `DRI 3`, `TearFree "true"`). This provides tear-free 60 FPS GPU compositing for Home Assistant dashboards, `backdrop-filter`, CSS gradients, Bubble Card, Mushroom, and Card Mod animations.
- **VA-API Video Decode:** Both `i965-va-driver` and `intel-media-va-driver` are installed. At startup, `kiosk-common.sh` probes `vainfo --display drm` preferring `i965` (most reliable on Broadwell HD 5500) and falling back to `iHD`.
- **Automatic Software Rendering Fallback:** If `/dev/dri/card*` is missing, GLX direct rendering fails, or Chromium crashes 3 times within 30 seconds in `hardware_acceleration: auto` mode, the supervisor automatically switches to SwiftShader software rendering so the kiosk remains operational.

---

## 2. Integrated Display & External Monitors

- **Auto-Detection (`display_output: auto`):** Automatically prefers the internal laptop panel (`eDP-*` or `LVDS-*`) and sets its native preferred resolution via `xrandr --auto --primary`. If no internal panel is active, it selects the first connected external monitor (`DP-*`, `HDMI-*`, `VGA-*`).
- **Explicit External Monitor:** To force an external monitor (e.g., connected via the EliteBook's DisplayPort), set `display_output` to the XRandR output name (such as `DP-1` or `DP-2`). When an explicit output is selected, other connected outputs are turned off to save GPU memory and power.
- **Hotplug Recovery:** The display manager checks for output changes every 30 seconds and re-applies resolution and DPMS settings automatically if a monitor is reconnected.

---

## 3. Display Brightness & Night-Time Dimming

- **Hardware Backlight:** On the HP EliteBook 840, the Linux kernel exposes `/sys/class/backlight/intel_backlight`. When writable inside the container, `kiosk-display.sh` adjusts the physical LED backlight directly, saving power and preserving contrast.
- **Software Fallback:** When HAOS mounts `/sys/class/backlight` read-only inside containers, `kiosk-display.sh` transparently falls back to `xrandr --output <OUT> --brightness <val>` so `display_brightness` and `night_dimming` still work smoothly without requiring `full_access: true`.

---

## 4. DPMS Sleep Without Host Suspend

- Setting `display_timeout` (default: `300` seconds) uses Xorg **DPMS** (`xset dpms`) to power off only the display panel.
- **Home Assistant OS is never suspended.** All automations, Zigbee/Z-Wave coordinators, and network services continue running uninterrupted.
- Pressing any key on the laptop keyboard or moving/tapping the trackpad immediately wakes the display.
- Set `display_timeout: 0` to keep the display awake indefinitely.
- Note: On a laptop running HAOS bare-metal, configure the BIOS/UEFI or HAOS kernel lid-switch behavior if you plan to close the lid while using an external monitor (for normal wall/desk kiosk use, keep the lid open).
