# Copilot Quick Intentions

## Mission
Keep this LED feedback service stable, understandable, and easy to operate on Orange Pi hardware.

## Intentions
- Preserve current behavior unless a change is explicitly requested.
- Prefer small, low-risk edits over broad refactors.
- Keep Home Assistant WebSocket mode as the primary path.
- Treat LVA WebSocket mode as secondary/fallback behavior.
- Keep hardware assumptions explicit: SPI over /dev/spidev1.0, 8 LEDs, LED 0 intentionally off.

## Working Rules
- Read relevant docs before changing behavior:
  - README.md
  - LED_CONFIG_README.md
  - HARDWARE_SETUP_ARMBIAN_SPI.md
- Keep config-driven behavior in led_config.json.
- Avoid hardcoding host-specific values when env overrides already exist.
- If changing state/event mappings, update docs in the same change.
- If adding dependencies, justify them and keep requirements minimal.

## Code Change Preferences
- Maintain clean stop/start animation transitions.
- Avoid blocking logic that prevents reconnect loops or graceful shutdown.
- Keep logging useful and concise.
- Do not introduce MQTT paths unless explicitly requested.

## Validation Checklist
- Service starts without syntax/import errors.
- HA WebSocket auth and subscribe flow remains intact.
- State-to-animation mapping still works for: idle, listening, processing, responding, muted, error, off.
- Docker files and mounted config path remain consistent.
- SPI assumptions in code and docs still match.

## When Unsure
- Ask for clarification before changing architecture.
- Prefer documenting assumptions rather than silently guessing.
