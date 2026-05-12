FROM debian:bookworm-slim

RUN apt-get update && apt-get install -y \
    pipewire \
    pipewire-pulse \
    wireplumber \
    libspa-0.2-bluetooth \
    bluez \
    bluez-tools \
    dbus \
    dbus-x11 \
    alsa-utils \
    procps \
    python3 \
    python3-dbus \
    python3-gi \
    libasound2-plugins \
    pulseaudio-utils \
    && rm -rf /var/lib/apt/lists/*

RUN mkdir -p /run/dbus /var/run/dbus /run/user/1000 \
             /etc/wireplumber/bluetooth.lua.d \
             /etc/wireplumber/main.lua.d \
             /etc/pipewire/pipewire.conf.d

# Bluetooth daemon config: device class (Loudspeaker)
RUN cat > /etc/bluetooth/main.conf << 'BTEOF'
[General]
Class = 0x240404
DiscoverableTimeout = 0
PairableTimeout = 0
BTEOF

# Increase quantum for stable buffer (reduced pops/jitter)
RUN cat > /etc/pipewire/pipewire.conf.d/10-quantum.conf << 'PWEOF'
context.properties = {
    default.clock.quantum       = 512
    default.clock.min-quantum   = 256
    default.clock.max-quantum   = 1024
    default.clock.allowed-rates = [ 44100 48000 ]
}
PWEOF

# Bluetooth monitor config + force SBC codec only
RUN cat > /etc/wireplumber/bluetooth.lua.d/50-bluez-config.lua << 'WPEOF'
bluez_monitor.properties = {
    ["with-logind"] = false,
    ["bluez5.codecs"] = "[ sbc ]",
}
WPEOF

# ALSA monitor: disable reservation
RUN echo 'alsa_monitor.properties["alsa.reserve"] = false' \
    > /etc/wireplumber/main.lua.d/50-alsa-config.lua

COPY entrypoint.sh /entrypoint.sh
COPY agent.py /agent.py
RUN chmod +x /entrypoint.sh /agent.py

ENTRYPOINT ["/entrypoint.sh"]
