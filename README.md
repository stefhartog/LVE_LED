# LED Feedback Service

This folder contains the LED feedback service used to drive a WS2812-style LED strip via SPI and react to voice assistant events from Home Assistant or the LVA peripheral WebSocket API.

Hardware setup notes for this Orange Pi/Armbian build are documented in [HARDWARE_SETUP_ARMBIAN_SPI.md](HARDWARE_SETUP_ARMBIAN_SPI.md).

## What it does
- Runs a standalone service that monitors voice assistant state changes and switches LED patterns based on events.
- **Primary mode**: Connects to Home Assistant WebSocket API for real-time satellite and mute state updates
- **Secondary mode**: Can connect to the LVA peripheral WebSocket API when available
- Uses SPI (spidev) to drive an 8 LED strip (LED 0 taped off, LEDs 1-7 active for animations)
- Maps voice assistant states to animations (listening, intent, TTS, idle, mute, error)

## Files
- led_feedback.py: Main log follower, event parser, and pattern switcher.
- state_patterns.py: SPI init and LED animation functions.

## Dependencies
- Python packages: spidev, websockets
- SPI enabled on the device (e.g., /dev/spidev1.0)
- Home Assistant WebSocket API or LVA peripheral WebSocket API

## Operating Modes

### Primary Mode: Home Assistant WebSocket
- Connects to Home Assistant WebSocket API
- Subscribes to `state_changed` events
- Fetches current states at startup so LEDs initialize immediately
- Filters entity IDs by configured prefixes and mute suffix

### Secondary Mode: LVA Peripheral WebSocket
- Connects to the LVA peripheral API when available
- Uses direct LVA events like `listening`, `thinking`, `tts_speaking`, and `muted`

## Docker Run

This project is intended to run as a container on the Orange Pi host.

1) Export your Home Assistant token in the shell where you run compose:

```bash
export HA_TOKEN='your_long_lived_token'
export HA_IP='192.168.1.101'
export HA_LVA_ENT_STATUS_PREFIX='assist_satellite.bedroom'
export HA_LVA_ENT_MUTE_PREFIX='switch.bedroom_lva_bedroom'
```

2) Build and start:

```bash
docker compose up -d --build
```

3) View logs:

```bash
docker compose logs -f lva-led
```

Notes:

- The container maps `/dev/spidev1.0` from host to container.
- `led_config.json` is mounted read-only into `/app/led_config.json`.
- HA token is passed via environment variable `HA_TOKEN`.
- Optional runtime overrides (useful in Portainer):
  - `HA_IP` sets the Home Assistant host IP for HA WebSocket mode.
  - `HA_LVA_ENT_STATUS_PREFIX` filters satellite status entities by prefix.
  - `HA_LVA_ENT_MUTE_PREFIX` filters mute switch entities by prefix.

## Host prerequisites

1) Enable SPI on the Orange Pi and make sure `/dev/spidev1.0` exists.
2) Apply the SPI permissions and pinctrl steps from [HARDWARE_SETUP_ARMBIAN_SPI.md](HARDWARE_SETUP_ARMBIAN_SPI.md).
3) Set `HA_TOKEN` and optional overrides before `docker compose up`.

## Useful commands
- **Build and start**:
  ```bash
  docker compose up -d --build
  ```

- **View logs**:
  ```bash
  docker compose logs -f lva-led
  ```

- **Stop the container**:
  ```bash
  docker compose down
  ```

## Configuration

All LED behavior (colors, animations, timing, and WebSocket settings) is configured in `led_config.json`:
- **hardware**: SPI device path, number of LEDs, SPI speed
- **brightness**: Global brightness multiplier and per-state overrides
- **colors**: Named RGB color definitions
- **states**: Animation type, color, and timing for each state (idle, listening, processing, responding, error, etc.)
- **ha_websocket**: Home Assistant WebSocket connection, token env var, entity filters
- **websocket**: LVA peripheral WebSocket connection

For detailed configuration reference and customization guide, see [LED_CONFIG_README.md](LED_CONFIG_README.md).

## Notes
- LED brightness is controlled by the `brightness` section in `led_config.json`
- LED 0 is taped off (black prepended so LEDs 1-7 are active/centered)
- State mapping: HA states (idle, listening, processing, responding) → LED states with animations
- When switching states, previous animation is properly stopped before starting the new one
- Startup state is fetched from Home Assistant immediately after WebSocket connect
- Docker is the supported runtime for this folder
