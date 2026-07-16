# LED Configuration Reference

This document describes the current `led_config.json` structure for the Docker-based LED feedback service.

The current code supports:

- Home Assistant WebSocket mode
- LVA peripheral WebSocket mode

It does not use legacy MQTT or journalctl configuration anymore.

## Files

- `led_config.json` - active runtime configuration
- `state_patterns.py` - animation functions and SPI output handling
- `led_feedback.py` - HA/LVA WebSocket event consumer that triggers animations

## Configuration Structure

### Hardware

```json
"hardware": {
  "num_leds": 8,
  "spi_bus": 1,
  "spi_device": 0,
  "spi_speed_hz": 4000000
}
```

- `num_leds`: total LED count on the strip
- `spi_bus`: SPI bus number
- `spi_device`: SPI chip select number
- `spi_speed_hz`: SPI clock speed used for WS2812 signal encoding

### Brightness

```json
"brightness": {
  "global": 0.4
}
```

- `global`: global brightness multiplier from `0.0` to `1.0`

### Colors

```json
"colors": {
  "blue": [0, 0, 50],
  "green": [0, 50, 0],
  "red": [50, 0, 0],
  "purple": [40, 0, 40]
}
```

Color values are configured as RGB tuples.

### States

Each state maps to an animation and its parameters.

```json
"states": {
  "listening": {
    "animation": "color_cycle_breathing",
    "color": "yellow",
    "brightness_multiplier": 1.0,
    "animation_params": {
      "min_brightness": 8,
      "step_delay": 0.02
    }
  }
}
```

Current states used by the code:

- `idle`
- `listening`
- `processing`
- `responding`
- `muted`
- `startup`
- `error`
- `off`

Available animations in `state_patterns.py`:

- `listening_inward`
- `cylon_bounce`
- `pulse_wave`
- `color_cycle_breathing`
- `solid_color`
- `all_off`

### LVA WebSocket Mode

```json
"websocket": {
  "enabled": false,
  "uri": "ws://192.168.1.148:6055",
  "reconnect_seconds": 3,
  "client_name": "orangepi_led"
}
```

- `enabled`: enable direct LVA peripheral WebSocket mode
- `uri`: full WebSocket endpoint for LVA peripheral API
- `reconnect_seconds`: reconnect delay after disconnect
- `client_name`: local logical name used in logs and animation ownership

### Home Assistant WebSocket Mode

```json
"ha_websocket": {
  "enabled": true,
  "uri": "ws://192.168.1.101:8123/api/websocket",
  "token_env": "HA_TOKEN",
  "token": "",
  "reconnect_seconds": 3,
  "switch_suffix": "mute",
  "entity_ids": [],
  "entity_prefixes": [
    "assist_satellite.bedroom",
    "switch.bedroom_lva_bedroom"
  ]
}
```

- `enabled`: enable HA WebSocket mode
- `uri`: Home Assistant WebSocket endpoint
- `token_env`: environment variable name that provides the HA token
- `token`: optional inline token, usually left blank
- `reconnect_seconds`: reconnect delay after disconnect
- `switch_suffix`: only matching `switch.` entities ending with this suffix are accepted
- `entity_ids`: optional exact-match entity allowlist
- `entity_prefixes`: prefix filter for tracked entities

## Docker Environment Overrides

The container can override part of the config via environment variables.

Supported overrides:

- `HA_TOKEN`
  - Used by `ha_websocket.token_env`
  - Recommended way to provide the Home Assistant long-lived token

- `HA_IP`
  - Overrides the host part of the HA WebSocket URI
  - Effective URI becomes `ws://<HA_IP>:8123/api/websocket`

- `HA_LVA_ENT_STATUS_PREFIX`
  - Overrides the assist satellite entity prefix filter
  - Example: `assist_satellite.bedroom`

- `HA_LVA_ENT_MUTE_PREFIX`
  - Overrides the mute switch entity prefix filter
  - Example: `switch.bedroom_lva_bedroom`

If either prefix override is set, the runtime prefix list is rebuilt from the environment values.

Example:

```bash
export HA_TOKEN='your_long_lived_token'
export HA_IP='192.168.1.101'
export HA_LVA_ENT_STATUS_PREFIX='assist_satellite.bedroom'
export HA_LVA_ENT_MUTE_PREFIX='switch.bedroom_lva_bedroom'
docker compose up -d --build
```

## Runtime Behavior

### HA WebSocket startup sync

When HA WebSocket mode connects successfully, the service:

1. authenticates to HA
2. subscribes to `state_changed`
3. fetches all current states with `get_states`
4. computes an initial LED state immediately

Startup error is only shown if all matched entities are `unknown` or `unavailable`.

### Mute handling

- Matching mute switches ending in `switch_suffix` map:
  - `on` -> `muted`
  - `off` -> `idle`

### LVA WebSocket event mapping

When LVA WebSocket mode is enabled, these events are mapped:

- `wake_word_detected` -> `listening`
- `listening` -> `listening`
- `thinking` -> `processing`
- `tts_speaking` -> `responding`
- `tts_finished` -> `idle`
- `idle` -> `idle`
- `pipeline_error` -> `error`
- `disconnected` -> `error`
- `timer_ringing` -> `error`

## Customization

### Change brightness

```json
"brightness": {
  "global": 0.3
}
```

### Change colors

```json
"colors": {
  "yellow": [70, 70, 0]
}
```

### Change animation speed

```json
"processing": {
  "animation_params": {
    "step_delay": 0.1
  }
}
```

### Add a new state

1. Add the state under `states`
2. Reuse an existing animation function from `state_patterns.py`
3. Update code only if you want a new HA or LVA event to map to it

## Technical Notes

- LED 0 is intentionally kept off so the visible animation is centered on LEDs 1-7.
- Hardware uses GRB output order internally for WS2812 compatibility.
- Config values are defined in RGB and converted automatically by the output code.
- Animations are stopped cleanly with a `threading.Event` when state changes.

## Troubleshooting

### LEDs not responding

- Check `/dev/spidev1.0` exists
- Verify SPI permissions and pinctrl setup from `HARDWARE_SETUP_ARMBIAN_SPI.md`
- Confirm brightness is not set too low

### HA WebSocket does not connect

- Verify `HA_TOKEN` is set in the container environment
- Verify HA is reachable on port `8123`
- Verify the entity prefixes match your actual Home Assistant entity IDs

### Wrong entities are affecting the LEDs

- Narrow `entity_prefixes`
- Use `entity_ids` for exact matching
- Keep `switch_suffix` set to `mute` to ignore unrelated switches

### Validate config JSON

```bash
python3 -m json.tool led_config.json
```
