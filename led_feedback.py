#!/usr/bin/env python3
"""LED feedback service with HA WebSocket and LVA WebSocket modes.

Mode priority:
1) HA WebSocket mode (recommended when you want HA-truth state)
2) LVA WebSocket mode (peripheral API)
"""
import asyncio
import json
import logging
import os
import threading

from state_patterns import play_state_animation, CONFIG

logging.basicConfig(level=logging.INFO, format='[LED] %(levelname)s: %(message)s')
_LOGGER = logging.getLogger(__name__)

# Extract LVA WebSocket config.
WS_CONFIG = CONFIG.get("websocket", {})
WS_ENABLED = WS_CONFIG.get("enabled", False)
WS_URI = WS_CONFIG.get("uri", "ws://127.0.0.1:6055")
WS_RECONNECT_SECONDS = float(WS_CONFIG.get("reconnect_seconds", 3.0))
WS_CLIENT_NAME = WS_CONFIG.get("client_name", "lva_led")

# Extract Home Assistant WebSocket config.
HA_WS_CONFIG = CONFIG.get("ha_websocket", {})
HA_WS_ENABLED = HA_WS_CONFIG.get("enabled", False)
HA_WS_URI = HA_WS_CONFIG.get("uri", "ws://127.0.0.1:8123/api/websocket")
HA_WS_TOKEN_ENV = HA_WS_CONFIG.get("token_env", "HA_TOKEN")
HA_WS_TOKEN = HA_WS_CONFIG.get("token", "")
HA_WS_RECONNECT_SECONDS = float(HA_WS_CONFIG.get("reconnect_seconds", 3.0))
HA_WS_ENTITY_IDS = set(HA_WS_CONFIG.get("entity_ids", []) or [])
HA_WS_ENTITY_PREFIXES = tuple(
    HA_WS_CONFIG.get(
        "entity_prefixes",
        ["assist_satellite.", "switch.manager_mute_"],
    )
)
HA_WS_SWITCH_SUFFIX = str(HA_WS_CONFIG.get("switch_suffix", "mute")).lower()

# Optional env overrides for portable deployments (e.g. Portainer stacks).
HA_IP_ENV = os.environ.get("HA_IP", "").strip()
HA_STATUS_PREFIX_ENV = os.environ.get("HA_LVA_ENT_STATUS_PREFIX", "").strip()
HA_MUTE_PREFIX_ENV = os.environ.get("HA_LVA_ENT_MUTE_PREFIX", "").strip()

if HA_IP_ENV:
    HA_WS_URI = f"ws://{HA_IP_ENV}:8123/api/websocket"

if HA_STATUS_PREFIX_ENV or HA_MUTE_PREFIX_ENV:
    prefixes = []
    if HA_STATUS_PREFIX_ENV:
        prefixes.append(HA_STATUS_PREFIX_ENV)
    if HA_MUTE_PREFIX_ENV:
        prefixes.append(HA_MUTE_PREFIX_ENV)
    HA_WS_ENTITY_PREFIXES = tuple(prefixes)

# Map HA satellite states to LED animation states
HA_STATE_TO_LED = {
    "idle": "idle",
    "listening": "listening",
    "processing": "processing",
    "responding": "responding",
    "error": "error",
    "unavailable": "error",
}

# Map LVA Peripheral API events to LED animation states.
WS_EVENT_TO_LED = {
    "wake_word_detected": "listening",
    "listening": "listening",
    "thinking": "processing",
    "tts_speaking": "responding",
    "tts_finished": "idle",
    "idle": "idle",
    "pipeline_error": "error",
    "disconnected": "error",
    "timer_ringing": "error",
}

# Track active animations per area
current_animations = {}  # area -> thread
current_stop_events = {}  # area -> threading.Event
animation_locks = {}

# Constants
ANIMATION_STOP_TIMEOUT = 0.5  # seconds to wait for animation thread to stop


def _get_or_create_lock(area: str) -> threading.RLock:
    """Get or create a reentrant lock for an area."""
    if area not in animation_locks:
        animation_locks[area] = threading.RLock()
    return animation_locks[area]


def _stop_animation_unlocked(area: str) -> None:
    """Stop the current animation for an area (caller must hold lock)."""
    if area in current_stop_events:
        current_stop_events[area].set()
    if area in current_animations:
        thread = current_animations[area]
        if thread and thread.is_alive():
            thread.join(timeout=ANIMATION_STOP_TIMEOUT)
        current_animations[area] = None
    if area in current_stop_events:
        del current_stop_events[area]


def _start_animation(area: str, state: str) -> None:
    """Start an animation for a given area and state."""
    lock = _get_or_create_lock(area)
    with lock:
        _stop_animation_unlocked(area)

        try:
            _LOGGER.info(f"[{area}] Starting animation for state: {state}")
            stop_event = threading.Event()
            current_stop_events[area] = stop_event
            thread = threading.Thread(
                target=play_state_animation,
                args=(state,),
                kwargs={"stop_event": stop_event},
                daemon=True,
                name=f"led-{area}"
            )
            thread.start()
            current_animations[area] = thread
        except Exception as e:
            _LOGGER.error(f"[{area}] Failed to start animation: {e}")


def websocket_mode():
    """Run LED service in WebSocket mode using LVA peripheral API events."""
    try:
        import websockets
    except ImportError:
        _LOGGER.error("websockets not installed. Install with: pip install websockets")
        return

    _LOGGER.info(f"Starting in WebSocket mode ({WS_URI})")
    area = WS_CLIENT_NAME
    is_muted = False

    async def _run():
        nonlocal is_muted
        while True:
            try:
                async with websockets.connect(WS_URI) as ws:
                    _LOGGER.info("[WS] Connected to LVA peripheral API")

                    async for raw in ws:
                        try:
                            msg = json.loads(raw)
                        except json.JSONDecodeError:
                            _LOGGER.warning(f"[WS] Invalid JSON ignored: {raw!r}")
                            continue

                        event = msg.get("event")
                        data = msg.get("data", {}) or {}

                        if event == "snapshot":
                            is_muted = bool(data.get("muted", False))
                            ha_connected = bool(data.get("ha_connected", True))
                            if is_muted:
                                _start_animation(area, "muted")
                            elif not ha_connected:
                                _start_animation(area, "error")
                            else:
                                _start_animation(area, "idle")
                            continue

                        if event == "muted":
                            is_muted = bool(data.get("muted", False))
                            _start_animation(area, "muted" if is_muted else "idle")
                            continue

                        if event == "zeroconf":
                            status = str(data.get("status", "")).lower()
                            if status == "connected" and not is_muted:
                                _start_animation(area, "idle")
                            elif status == "getting_started" and not is_muted:
                                _start_animation(area, "error")
                            continue

                        state = WS_EVENT_TO_LED.get(event)
                        if state:
                            if is_muted and state == "idle":
                                state = "muted"
                            _LOGGER.info(f"[WS] Event: {event} -> {state}")
                            _start_animation(area, state)

            except KeyboardInterrupt:
                raise
            except Exception as e:
                _LOGGER.warning(f"[WS] Disconnected: {e}")
                _start_animation(area, "error")
                await asyncio.sleep(max(WS_RECONNECT_SECONDS, 0.5))

    try:
        asyncio.run(_run())
    except KeyboardInterrupt:
        _LOGGER.info("WebSocket mode stopped by user")
        _start_animation(area, "off")


def _should_handle_ha_entity(entity_id: str) -> bool:
    if HA_WS_ENTITY_IDS:
        return entity_id in HA_WS_ENTITY_IDS
    if not entity_id.startswith(HA_WS_ENTITY_PREFIXES):
        return False

    if entity_id.startswith("switch."):
        return entity_id.lower().endswith(HA_WS_SWITCH_SUFFIX)

    return True


def _map_ha_entity_to_led_state(entity_id: str, ha_state: str) -> str:
    state = (ha_state or "").lower()
    if entity_id.startswith("switch.") and entity_id.endswith("mute"):
        return "muted" if state in ("on", "true", "1") else "idle"
    if state in HA_STATE_TO_LED:
        return HA_STATE_TO_LED[state]
    if state in ("unknown", "unavailable"):
        return "error"
    return "off"


def _startup_state_priority(state: str) -> int:
    return {
        "muted": 100,
        "error": 90,
        "responding": 80,
        "processing": 70,
        "listening": 60,
        "idle": 50,
        "off": 0,
    }.get(state, 0)


def _compute_startup_led_state(ha_states: list[dict]) -> str:
    best_state = "off"
    best_priority = -1
    muted_active = False
    matched_count = 0
    unknown_count = 0

    for item in ha_states:
        entity_id = str(item.get("entity_id", ""))
        if not entity_id or not _should_handle_ha_entity(entity_id):
            continue

        matched_count += 1
        ha_state = str(item.get("state", ""))
        led_state = _map_ha_entity_to_led_state(entity_id, ha_state)

        if entity_id.startswith("switch.") and entity_id.endswith("mute") and led_state == "muted":
            muted_active = True

        if ha_state.lower() in ("unknown", "unavailable"):
            unknown_count += 1
            p = 1
        else:
            p = _startup_state_priority(led_state)

        if p > best_priority:
            best_priority = p
            best_state = led_state

    if muted_active:
        return "muted"
    if matched_count > 0 and unknown_count == matched_count:
        return "error"
    return best_state


def ha_websocket_mode():
    """Run LED service from Home Assistant state_changed events via WS API."""
    try:
        import websockets
    except ImportError:
        _LOGGER.error("websockets not installed. Install with: pip install websockets")
        if WS_ENABLED:
            return websocket_mode()
        return

    token = HA_WS_TOKEN or os.environ.get(HA_WS_TOKEN_ENV, "")
    if not token:
        _LOGGER.error(
            "HA WebSocket token missing. Set %s env var or configure ha_websocket.token",
            HA_WS_TOKEN_ENV,
        )
        if WS_ENABLED:
            return websocket_mode()
        return

    area = WS_CLIENT_NAME
    _LOGGER.info(f"Starting in HA WebSocket mode ({HA_WS_URI})")

    async def _run():
        while True:
            try:
                async with websockets.connect(HA_WS_URI) as ws:
                    first = json.loads(await ws.recv())
                    if first.get("type") != "auth_required":
                        raise RuntimeError(f"Unexpected HA WS greeting: {first}")

                    await ws.send(json.dumps({"type": "auth", "access_token": token}))
                    auth_resp = json.loads(await ws.recv())
                    if auth_resp.get("type") != "auth_ok":
                        raise RuntimeError(f"HA auth failed: {auth_resp}")

                    await ws.send(
                        json.dumps(
                            {
                                "id": 1,
                                "type": "subscribe_events",
                                "event_type": "state_changed",
                            }
                        )
                    )

                    sub_ack = json.loads(await ws.recv())
                    if not sub_ack.get("success", False):
                        raise RuntimeError(f"HA subscribe failed: {sub_ack}")

                    _LOGGER.info("[HA-WS] Connected and subscribed to state_changed")

                    await ws.send(json.dumps({"id": 2, "type": "get_states"}))
                    states_resp = json.loads(await ws.recv())
                    if states_resp.get("type") == "result" and states_resp.get("success", False):
                        states = states_resp.get("result", []) or []
                        initial_state = _compute_startup_led_state(states)
                        _LOGGER.info(f"[HA-WS] Startup state -> {initial_state}")
                        _start_animation(area, initial_state)
                    else:
                        _LOGGER.warning(f"[HA-WS] get_states failed: {states_resp}")

                    async for raw in ws:
                        msg = json.loads(raw)
                        if msg.get("type") != "event":
                            continue

                        event = (msg.get("event") or {}).get("data") or {}
                        entity_id = event.get("entity_id", "")
                        if not entity_id or not _should_handle_ha_entity(entity_id):
                            continue

                        new_state = event.get("new_state") or {}
                        ha_state = str(new_state.get("state", ""))
                        led_state = _map_ha_entity_to_led_state(entity_id, ha_state)

                        _LOGGER.info(f"[HA-WS] {entity_id}: {ha_state} -> {led_state}")
                        _start_animation(area, led_state)

            except KeyboardInterrupt:
                raise
            except Exception as e:
                _LOGGER.warning(f"[HA-WS] Disconnected: {e}")
                _start_animation(area, "error")
                await asyncio.sleep(max(HA_WS_RECONNECT_SECONDS, 0.5))

    try:
        asyncio.run(_run())
    except KeyboardInterrupt:
        _LOGGER.info("HA WebSocket mode stopped by user")
        _start_animation(area, "off")


def main():
    """Main entry point: detect mode and run."""
    _LOGGER.info("=" * 50)
    _LOGGER.info("LED Feedback Service")
    _LOGGER.info("=" * 50)

    if HA_WS_ENABLED:
        _LOGGER.info("HA WebSocket configuration detected, attempting HA WebSocket mode...")
        ha_websocket_mode()
    elif WS_ENABLED:
        _LOGGER.info("WebSocket configuration detected, attempting WebSocket mode...")
        websocket_mode()
    else:
        _LOGGER.warning("No enabled HA or LVA WebSocket mode found in config")


if __name__ == "__main__":
    main()
