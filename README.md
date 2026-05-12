# bluetooth_server-speaker
A container to use a server connected to speakers as a bluetooth A2DP device


# Bluetooth A2DP Sound Server

Containerized Bluetooth audio receiver using PipeWire + WirePlumber. Routes audio from your phone to any ALSA-capable speaker — no desktop environment needed.

## Requirements

- Linux host with **Podman** (or Docker with Compose)
- **USB Bluetooth adapter** (tested with Realtek-based dongles)
- **ALSA-capable audio device** (`/dev/snd`, e.g. USB sound card, HDMI audio, onboard audio)
- **podman-compose** or **docker-compose**

## Files

| File | Purpose |
|------|---------|
| `Dockerfile` | Container image definition — installs PipeWire, BlueZ, Python, and config files |
| `entrypoint.sh` | Startup script — starts D-Bus, bluetoothd, pairing agent, PipeWire, WirePlumber, audio bridge |
| `agent.py` | D-Bus pairing agent — auto-accepts pairing requests (DisplayYesNo capability) |
| `docker-compose.yml` | Container runtime config — host networking, device mounts, privileged mode |

## Quick Start

### 1. Create the trusted devices file

Create `/etc/bluetooth/trusted-devices` on the **host** (this is mounted into the container). Add one MAC address per line:

```
AA:BB:CC:DD:EE:FF
11:22:33:44:55:66  Optional comment
```

Devices listed here are automatically marked as trusted every 30 seconds. Without this file, you'll need to trust devices manually via `bluetoothctl`.

### 2. Build the container

```bash
cd github-bluetooth-server
sudo podman build --no-cache -t bluetooth-speaker .
```

### 3. Start the container

```bash
sudo podman-compose -f docker-compose.yml up -d
```

### 4. Monitor startup

```bash
sudo podman logs -f bluetooth-speaker
```

Wait for:

```
[agent] Registered (DisplayYesNo)
[bt] All services running.
```

### 5. Pair from your phone

1. Open Bluetooth settings on your phone
2. Scan for devices — select **HiFi_server**
3. Accept the pairing — no PIN needed (the agent auto-confirms)
4. Start playing music

### 6. (Optional) Trust the device after successful pairing

If you didn't create `/etc/bluetooth/trusted-devices` in step 1, trust the device so it reconnects automatically:

```bash
sudo podman exec -it bluetooth-speaker bluetoothctl trust XX:XX:XX:XX:XX:XX
```

Replace `XX:XX:XX:XX:XX:XX` with your phone's Bluetooth MAC.

---

## Architecture

```
Phone ──A2DP (SBC)──► Bluetooth USB Dongle
                           │
                      bluetoothd
                           │
                 PipeWire (bluez_input node)
                           │
              ┌────────────┴────────────┐
              │ pw-link (if ALSA sink   │
              │   node exists)          │
              │           OR            │
              │ pw-record | aplay       │
              │   (fallback pipe)       │
              └────────────┬────────────┘
                           │
                   WirePlumber (ALSA sink)
                           │
                       ALSA hw:0,0
                           │
                       Speakers
```

### Startup sequence

1. **D-Bus** — system bus and session bus start
2. **bluetoothd** — BlueZ daemon starts (SDP, A2DP registration)
3. **Adapter config** — Bluetooth adapter powered on, set discoverable + pairable
4. **Pairing agent** — Python D-Bus agent registers with DisplayYesNo capability (auto-confirms pairing requests)
5. **PipeWire** — audio graph engine starts
6. **PipeWire-Pulse** — PulseAudio compatibility layer starts
7. **WirePlumber** — session manager starts (manages ALSA and Bluetooth devices)
8. **Audio bridge** — waits for a Bluetooth audio source, then either:
   - Links it directly to the ALSA output node via `pw-link` (preferred — no clock drift)
   - Pipes it through `pw-record | aplay -D default` with large buffers (fallback)

### Audio bridge logic

The bridge loop runs in the background and:

1. Checks for active `bluez_input.*` nodes (Bluetooth audio from phone)
2. Checks for `alsa_output.*` nodes (ALSA output sinks) via `pw-dump` JSON parsing
3. If both exist: connects them directly with `pw-link` (single clock domain — no jitter)
4. If no ALSA sink node found: uses `pw-record` piped to `aplay -D default` with 1s PipeWire latency and 2.7s ALSA buffer (eliminates underruns)

---

## Configuration

### Bluetooth adapter class

In `Dockerfile` (`/etc/bluetooth/main.conf`):

```ini
[General]
Class = 0x240404
DiscoverableTimeout = 0
PairableTimeout = 0
```

- `0x240404` = Audio/Video (Major), Loudspeaker (Minor), Audio + Networking (Service)
- Timeouts set to 0 (never time out)

To change the adapter name shown on phones, modify `entrypoint.sh`:

```bash
bluetoothctl system-alias "My Speaker Name"
```

### Codec selection

In `Dockerfile` (`/etc/wireplumber/bluetooth.lua.d/50-bluez-config.lua`):

```lua
bluez_monitor.properties = {
    ["with-logind"] = false,
    ["bluez5.codecs"] = "[ sbc ]",
}
```

Currently configured for **SBC only** (widest compatibility, lowest jitter). To enable other codecs, change to:

```lua
["bluez5.codecs"] = "[ sbc_xq sbc aptx aptx_hd ldac ]",
```

Codec order is preference (first = most preferred). SBC is always recommended for stability.

### PipeWire audio buffers

In `Dockerfile` (`/etc/pipewire/pipewire.conf.d/10-quantum.conf`):

```
default.clock.quantum       = 512
default.clock.min-quantum   = 256
default.clock.max-quantum   = 1024
default.clock.allowed-rates = [ 44100 48000 ]
```

Larger quantum values reduce CPU usage and jitter at the cost of latency. Adjust if you experience pops or high delay.

### ALSA monitor reservation

In `Dockerfile` (`/etc/wireplumber/main.lua.d/50-alsa-config.lua`):

```lua
alsa_monitor.properties["alsa.reserve"] = false
```

Required in containers to prevent ALSA device reservation conflicts with other processes.

---

## docker-compose.yml explained

```yaml
services:
  bluetooth:
    build: .
    image: bluetooth-speaker
    restart: unless-stopped
    network_mode: host        # Required for Bluetooth adapter access
    pid: host                 # Allows debugging tools (btmon, etc.)
    privileged: true          # Required for HCI operations
    security_opt:
      - label=disable         # Disable SELinux labeling (Podman)
      - seccomp=unconfined    # Allow Bluetooth syscalls
    cap_add:
      - NET_ADMIN             # Manage network interfaces (Bluetooth)
      - NET_RAW               # Raw socket access (Bluetooth HCI)
      - SYS_ADMIN             # Various admin operations
      - SYS_NICE              # Real-time audio scheduling
    ulimits:
      rtprio: 99              # Real-time priority for audio
      memlock: -1             # Lock memory for audio buffers
    environment:
      - XDG_RUNTIME_DIR=/run/user/1000
      - PIPEWIRE_RUNTIME_DIR=/run/user/1000
      - DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
      - DBUS_SYSTEM_BUS_ADDRESS=unix:path=/run/dbus/system_bus_socket
    volumes:
      - /var/lib/bluetooth:/var/lib/bluetooth              # Persist pairing data
      - /etc/bluetooth/trusted-devices:/etc/bluetooth/trusted-devices:ro  # Trusted MACs
    devices:
      - /dev/bus/usb          # USB Bluetooth adapter
      - /dev/snd              # ALSA audio hardware
```

### Key volume mounts

| Host path | Container path | Purpose |
|-----------|---------------|---------|
| `/var/lib/bluetooth` | `/var/lib/bluetooth` | Stores Bluetooth pairing keys. Persistent across container restarts — devices stay paired. |
| `/etc/bluetooth/trusted-devices` | `/etc/bluetooth/trusted-devices:ro` | List of trusted device MAC addresses (read-only in container). |

---

## Trusted Devices Setup

The container reads `/etc/bluetooth/trusted-devices` and trusts each MAC address every 30 seconds. This allows paired devices to reconnect automatically without re-pairing.

### File format

```
AA:BB:CC:DD:EE:FF
11:22:33:44:55:66  My Phone
```

- One MAC per line
- Comments after the MAC (space-separated) are ignored
- Blank lines are ignored
- Must be readable by the container (permissions 644)

### Finding your phone's MAC address

**Android**: Settings → About Phone → Status → Bluetooth address

**iOS**: Settings → General → About → Bluetooth (note: iOS randomizes MACs for privacy)

**From the container logs**: When a device connects, its MAC appears in:

```
[agent] RequestConfirmation /org/bluez/hci0/dev_AA_BB_CC_DD_EE_FF 123456 → accepted
```

Note the underscores are separators — the actual MAC is `AA:BB:CC:DD:EE:FF`.

### Without the trusted devices file

If you skip creating the file, pair normally from your phone. After pairing succeeds, trust the device by exec'ing into the container:

```bash
sudo podman exec -it bluetooth-speaker bluetoothctl trust AA:BB:CC:DD:EE:FF
```

---

## Troubleshooting

### No sound

1. Check the container logs for the bridge message:

   ```
   [bt] Linking bluez_input.XX_XX_XX_XX_XX_XX -> alsa_output.XXXX
   ```

   If you see **"No ALSA sink found, using pipe bridge"**, the ALSA output node wasn't detected. Verify your sound card is accessible:

   ```bash
   sudo podman exec bluetooth-speaker aplay -l
   ```

2. Check ALSA volume isn't muted:

   ```bash
   sudo podman exec bluetooth-speaker alsamixer
   ```

3. If using `hw:0,0`, verify the device index matches your sound card.

### Phone can't pair

1. Verify the agent is running in the logs:

   ```
   [agent] Registered (DisplayYesNo)
   ```

2. If the agent failed, check for D-Bus errors. The agent needs the system D-Bus socket at `/run/dbus/system_bus_socket`.

3. Make sure the adapter is discoverable:

   ```
   Discoverable: yes
   ```

### Bluetooth adapter not found

1. Check `hciconfig` output in the startup logs. Look for:

   ```
   UP RUNNING PSCAN ISCAN
   ```

2. If the adapter stays `DOWN`, unplug and re-plug the USB Bluetooth dongle, then restart the container:

   ```bash
   sudo podman-compose -f docker-compose.yml restart
   ```

3. Verify the dongle is visible on the host:

   ```bash
   lsusb | grep -i bluetooth
   ```

### Audio stuttering / jitter

The bridge uses `pw-link` by default (direct PipeWire connection — no clock drift). If it falls back to the pipe method, jitter can occur. To force `pw-link`, make sure WirePlumber detects your ALSA output node. Run inside the container:

```bash
pw-dump | grep -A5 alsa_output
```

If no ALSA output node appears, your sound card may not be detected. Check `/dev/snd` is mounted in `docker-compose.yml`.

### Device won't reconnect after container restart

Pairing data is stored in `/var/lib/bluetooth` on the host. If this volume mount is missing or empty, pairing data is lost. Verify the mount exists:

```bash
ls -la /var/lib/bluetooth/
```

You should see a directory named after your adapter's MAC (e.g., `B0:AC:82:BF:DA:EC/`).

### Changing the adapter alias

The default alias "HiFi_server" can be changed by adding to the keepalive loop in `entrypoint.sh`:

```bash
bluetoothctl system-alias "My Custom Speaker"
```

---

## License

MIT
