#!/bin/bash

export XDG_RUNTIME_DIR=/run/user/1000
export PIPEWIRE_RUNTIME_DIR=/run/user/1000
export DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1000/bus"
export DBUS_SYSTEM_BUS_ADDRESS="unix:path=/run/dbus/system_bus_socket"

cat > /etc/environment << 'ENVEOF'
XDG_RUNTIME_DIR=/run/user/1000
PIPEWIRE_RUNTIME_DIR=/run/user/1000
DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket
ENVEOF

rm -f /run/dbus/pid /var/run/dbus/pid
rm -rf /run/user/1000/pipewire-0 /tmp/pipewire-0
mkdir -p /run/user/1000
chmod 700 /run/user/1000

echo "[bt] Bluetooth controller state:"
hciconfig -a hci0 2>/dev/null | head -8 || echo "[bt] (no hci0 found)"

echo "[bt] Starting system D-Bus..."
dbus-daemon --system --fork
sleep 1

echo "[bt] Starting session D-Bus..."
dbus-daemon --session \
    --address="unix:path=/run/user/1000/bus" \
    --fork --nopidfile --syslog-only
sleep 1

echo "[bt] Starting bluetoothd..."
DBUS_SYSTEM_BUS_ADDRESS="unix:path=/run/dbus/system_bus_socket" \
    bluetoothd --nodetach &
sleep 2

echo "[bt] Configuring adapter..."
bluetoothctl power on             || true
bluetoothctl discoverable on      || true
bluetoothctl pairable on          || true
bluetoothctl discoverable-timeout 0 || true

echo "[bt] Adapter info:"
timeout 3 bluetoothctl show 2>/dev/null | grep -E "(Class:|Name:|Alias:|Powered:|Discoverable:|Pairable:|UUID.*Audio|UUID.*A2DP)" || true
echo "[bt] HCI state after power-on:"
hciconfig -a hci0 2>/dev/null | head -5 || true
echo ""

# Do NOT pre-trust devices — let pairing happen naturally first.
# Trust will be applied after successful pairing in the keepalive loop.

echo "[bt] Starting pairing agent..."
PYTHONUNBUFFERED=1 /agent.py &
AGENT_PID=$!
sleep 3
if kill -0 $AGENT_PID 2>/dev/null; then
    echo "[bt] Agent running (PID $AGENT_PID)"
else
    echo "[bt] WARNING: agent exited, restarting..."
    PYTHONUNBUFFERED=1 /agent.py &
fi

echo "[bt] Starting PipeWire..."
env -i \
    HOME=/root \
    XDG_RUNTIME_DIR=/run/user/1000 \
    PIPEWIRE_RUNTIME_DIR=/run/user/1000 \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1000/bus" \
    DBUS_SYSTEM_BUS_ADDRESS="unix:path=/run/dbus/system_bus_socket" \
    pipewire &
sleep 3

echo "[bt] Starting PipeWire-Pulse..."
env -i \
    HOME=/root \
    XDG_RUNTIME_DIR=/run/user/1000 \
    PIPEWIRE_RUNTIME_DIR=/run/user/1000 \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1000/bus" \
    DBUS_SYSTEM_BUS_ADDRESS="unix:path=/run/dbus/system_bus_socket" \
    pipewire-pulse &
sleep 3

echo "[bt] Starting WirePlumber..."
env -i \
    HOME=/root \
    XDG_RUNTIME_DIR=/run/user/1000 \
    PIPEWIRE_RUNTIME_DIR=/run/user/1000 \
    DBUS_SESSION_BUS_ADDRESS="unix:path=/run/user/1000/bus" \
    DBUS_SYSTEM_BUS_ADDRESS="unix:path=/run/dbus/system_bus_socket" \
    wireplumber &
sleep 5

# Dump PipeWire nodes for diagnostics
echo "[bt] PipeWire nodes:"
XDG_RUNTIME_DIR=/run/user/1000 pw-cli list-objects 2>/dev/null \
    | grep -E '(node\.name|node\.description)' | head -10 || true

# Audio bridge: prefer pw-link (no clock drift), fall back to pw-record|aplay
echo "[bt] Starting audio bridge..."
(
    while true; do
        SOURCE=$(pw-cli list-objects 2>/dev/null \
            | grep -oP 'bluez_input\.\S+' | head -1 | tr -d '",')
        [ -z "$SOURCE" ] && sleep 2 && continue

        # Try pw-link first (single clock domain)
        ALSA=$(pw-dump 2>/dev/null | python3 -c 'import json,sys
for o in json.load(sys.stdin):
    n=o.get("info",{}).get("props",{}).get("node.name","")
    if n.startswith("alsa_output"): print(n); break
' 2>/dev/null)
        if [ -n "$ALSA" ]; then
            echo "[bt] Linking $SOURCE -> $ALSA"
            pw-link "$SOURCE" "$ALSA" 2>&1 || true
            sleep 5
        else
            # Fallback: pw-record -> aplay with large buffers
            echo "[bt] No ALSA sink found, using pipe bridge"
            pw-record --target "$SOURCE" --rate=48000 --format=s16 --channels=2 \
                --latency=1000 - 2>&1 | \
            aplay -D default -f S16_LE -r 48000 -c 2 \
                --buffer-size=131072 --period-size=65536 - 2>&1
        fi
        sleep 2
    done
) &
echo "[bt] All services running."

# Keepalive: maintain discoverable/pairable + trust devices after pairing
TRUSTED_FILE="/etc/bluetooth/trusted-devices"
while true; do
    bluetoothctl discoverable on 2>/dev/null   || true
    bluetoothctl pairable on     2>/dev/null   || true
    # Apply trusted devices periodically (after pairing has had time to complete)
    if [ -f "$TRUSTED_FILE" ]; then
        while IFS= read -r line; do
            mac=$(echo "$line" | sed 's/#.*//' | awk '{print $1}')
            [ -z "$mac" ] && continue
            bluetoothctl trust "$mac" 2>/dev/null || true
        done < "$TRUSTED_FILE"
    fi
    sleep 30
done
