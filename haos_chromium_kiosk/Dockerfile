# Explicit, version-pinned multi-arch Home Assistant Debian base image.
# Home Assistant Supervisor 2026.4+ no longer injects BUILD_FROM by default;
# providing a concrete default guarantees reproducible local and CI builds.
ARG BUILD_FROM=ghcr.io/home-assistant/base-debian:trixie-2026.11.1

# Stage 1: Build tiny LD_PRELOAD shim (libno-tty0.so) so compilers stay out of the runtime image.
# hadolint ignore=DL3006
FROM ${BUILD_FROM} AS shim-builder
ENV DEBIAN_FRONTEND=noninteractive
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends gcc libc6-dev \
    && rm -rf /var/lib/apt/lists/*
COPY src/no_tty0.c /tmp/no_tty0.c
RUN gcc -shared -fPIC -O2 -Wall -Wextra -Werror /tmp/no_tty0.c -o /tmp/libno-tty0.so -ldl

# Stage 2: Minimal runtime image
# hadolint ignore=DL3006
FROM ${BUILD_FROM}

ARG BUILD_ARCH="amd64"
ARG BUILD_VERSION="1.0.2"

ENV DEBIAN_FRONTEND=noninteractive \
    DISPLAY=:0 \
    XDG_RUNTIME_DIR=/run/kiosk/xdg

# Install minimal Xorg display stack, Intel Broadwell (HD 5500) Mesa + VA-API drivers,
# Chromium, and lightweight utilities. No desktop environment is installed.
# hadolint ignore=DL3008
RUN apt-get update \
    && apt-get install -y --no-install-recommends \
        ca-certificates \
        chromium \
        curl \
        dbus-x11 \
        fonts-dejavu-core \
        fonts-noto-color-emoji \
        i965-va-driver \
        intel-media-va-driver \
        libgl1-mesa-dri \
        libglx-mesa0 \
        libva-drm2 \
        libva-x11-2 \
        libva2 \
        mesa-utils \
        openbox \
        procps \
        unclutter-xfixes \
        vainfo \
        x11-utils \
        x11-xserver-utils \
        xserver-xorg-core \
        xserver-xorg-input-libinput \
        xserver-xorg-video-fbdev \
    && rm -rf /var/lib/apt/lists/* \
    && rm -rf /tmp/* /var/tmp/*

# Create unprivileged kiosk user for running Chromium with sandboxing intact.
RUN groupadd --gid 1000 kiosk \
    && useradd --uid 1000 --gid 1000 --create-home --shell /usr/sbin/nologin kiosk \
    && for grp in video render input; do \
         if getent group "${grp}" >/dev/null 2>&1; then \
           usermod -aG "${grp}" kiosk; \
         fi; \
       done

# Copy compiled Xorg /dev/tty0 shim from builder stage
COPY --from=shim-builder /tmp/libno-tty0.so /usr/local/lib/libno-tty0.so

# Copy root filesystem overlay (S6-Overlay v3 services, scripts, policies, Xorg config)
COPY rootfs /

# Ensure scripts and S6 service executables have strict, correct permissions
RUN chmod 0755 \
        /usr/local/lib/libno-tty0.so \
        /usr/local/lib/kiosk-common.sh \
        /usr/local/bin/kiosk-display.sh \
        /usr/local/bin/kiosk-browser.sh \
        /usr/local/bin/kiosk-benchmark.sh \
        /etc/s6-overlay/scripts/init-kiosk.sh \
        /etc/s6-overlay/s6-rc.d/xorg/run \
        /etc/s6-overlay/s6-rc.d/xorg/finish \
        /etc/s6-overlay/s6-rc.d/display-manager/run \
        /etc/s6-overlay/s6-rc.d/display-manager/finish \
        /etc/s6-overlay/s6-rc.d/chromium-kiosk/run \
        /etc/s6-overlay/s6-rc.d/chromium-kiosk/finish \
    && chmod 0644 \
        /etc/s6-overlay/s6-rc.d/init-kiosk/up \
        /etc/X11/xorg.conf.d/10-kiosk.conf \
        /etc/xdg/openbox/rc.xml \
        /etc/chromium/policies/managed/kiosk-policy.json \
        /usr/local/share/kiosk/reconnecting.html

LABEL \
    io.hass.name="HAOS Chromium Kiosk" \
    io.hass.description="Lightweight, hardware-accelerated Chromium kiosk for local Home Assistant OS displays" \
    io.hass.arch="${BUILD_ARCH}" \
    io.hass.type="app" \
    io.hass.version="${BUILD_VERSION}" \
    org.opencontainers.image.title="HAOS Chromium Kiosk" \
    org.opencontainers.image.description="Lightweight, hardware-accelerated Chromium kiosk for local Home Assistant OS displays" \
    org.opencontainers.image.source="https://github.com/Sirr-ah/haos-chromium-kiosk" \
    org.opencontainers.image.licenses="MIT"
