#!/usr/bin/env bash
set -euo pipefail

# Host setup and verification for Orange Pi SPI LED service prerequisites.
# It checks first, then applies fixes where possible, then re-checks.

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ARMBIAN_ENV="/boot/armbianEnv.txt"
OVERLAY_NAME="spi1-pinctrl-fix"
DTS_FILE="${ROOT_DIR}/spi1-pinctrl-fix.dts"
DTBO_LOCAL="${ROOT_DIR}/${OVERLAY_NAME}.dtbo"
DTBO_BOOT="/boot/overlay-user/${OVERLAY_NAME}.dtbo"
UDEV_RULE_FILE="/etc/udev/rules.d/99-spi-permissions.rules"
UDEV_RULE_LINE='SUBSYSTEM=="spidev", GROUP="spi", MODE="0660"'
SPI_DEV="/dev/spidev1.0"
REQUIREMENTS_FILE="${ROOT_DIR}/requirements.txt"
TARGET_USER="${SUDO_USER:-${USER:-}}"

NEEDS_REBOOT=0
CHECK_ONLY=0
HOST_PYTHON=0
RUN_LED_TEST=0

SPI_BUS=1
SPI_CS=0
TEST_NUM_LEDS=8

usage() {
  cat <<'EOF'
Usage:
  ./setup_spi_host.sh                  # Docker-host checks, fix missing host setup, re-check
  ./setup_spi_host.sh --check-only     # check only, no changes
  ./setup_spi_host.sh --host-python    # also check/fix host Python modules (bare-metal mode)
  ./setup_spi_host.sh --led-test       # run a short SPI LED flash test after checks
  ./setup_spi_host.sh -h|--help        # show this help
EOF
}

parse_args() {
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --check-only)
        CHECK_ONLY=1
        shift
        ;;
      --host-python)
        HOST_PYTHON=1
        shift
        ;;
      --led-test)
        RUN_LED_TEST=1
        shift
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        echo "[ERROR] Unknown argument: $1" >&2
        usage
        exit 2
        ;;
    esac
  done
}

if [[ ${EUID} -eq 0 ]]; then
  SUDO=""
else
  if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo"
  else
    echo "[ERROR] This script needs root for fixes and 'sudo' is not available." >&2
    exit 1
  fi
fi

ok() { echo "[ OK ] $*"; }
warn() { echo "[WARN] $*"; }
info() { echo "[INFO] $*"; }
fix() { echo "[FIX ] $*"; }

require_file() {
  local file="$1"
  local label="$2"
  if [[ -f "$file" ]]; then
    ok "$label found: $file"
    return 0
  fi
  warn "$label missing: $file"
  return 1
}

has_word() {
  local haystack="$1"
  local needle="$2"
  [[ " $haystack " == *" $needle "* ]]
}

get_key_value() {
  local key="$1"
  if [[ -f "$ARMBIAN_ENV" ]]; then
    awk -F= -v k="$key" '$1==k {print $2}' "$ARMBIAN_ENV" | tail -n 1
  fi
}

set_key_value() {
  local key="$1"
  local value="$2"
  $SUDO touch "$ARMBIAN_ENV"
  if grep -q "^${key}=" "$ARMBIAN_ENV"; then
    $SUDO sed -i "s|^${key}=.*|${key}=${value}|" "$ARMBIAN_ENV"
  else
    echo "${key}=${value}" | $SUDO tee -a "$ARMBIAN_ENV" >/dev/null
  fi
}

append_word_to_key() {
  local key="$1"
  local word="$2"
  local current
  current="$(get_key_value "$key")"

  if [[ -z "$current" ]]; then
    set_key_value "$key" "$word"
    return
  fi

  if has_word "$current" "$word"; then
    return
  fi

  set_key_value "$key" "${current} ${word}"
}

python_module_ok() {
  local module="$1"
  python3 - <<PY >/dev/null 2>&1
import ${module}
PY
}

ensure_local_defaults() {
  if [[ ! -f "$DTS_FILE" ]]; then
    fix "Creating default overlay source: $DTS_FILE"
    cat >"$DTS_FILE" <<'EOF'
/dts-v1/;
/plugin/;

/ {
    compatible = "allwinner,sun50i-h616", "allwinner,sun50i-h618";

    fragment@0 {
        target-path = "/soc/spi@5011000";

        __overlay__ {
            status = "okay";
            pinctrl-names = "default";
            pinctrl-0 = <&spi1_pins &spi1_cs0_pin>;
            #address-cells = <1>;
            #size-cells = <0>;

            spidev@0 {
                compatible = "rohm,dh2228fv";
                reg = <0>;
                status = "okay";
                spi-max-frequency = <4000000>;
            };
        };
    };
};
EOF
  else
    ok "DTS source already present: $DTS_FILE"
  fi

  if [[ ! -f "$REQUIREMENTS_FILE" ]]; then
    fix "Creating default requirements file: $REQUIREMENTS_FILE"
    cat >"$REQUIREMENTS_FILE" <<'EOF'
websockets>=12,<14
spidev>=3.6
EOF
  else
    ok "requirements file already present: $REQUIREMENTS_FILE"
  fi
}

install_python_requirements() {
  if [[ ! -f "$REQUIREMENTS_FILE" ]]; then
    warn "requirements.txt not found at $REQUIREMENTS_FILE; skipping python dependency fix"
    return
  fi

  if ! command -v python3 >/dev/null 2>&1; then
    fix "Installing python3"
    $SUDO apt-get update
    $SUDO apt-get install -y python3
  fi

  if ! command -v pip3 >/dev/null 2>&1; then
    fix "Installing pip3 and build tooling for spidev"
    $SUDO apt-get update
    $SUDO apt-get install -y python3-pip python3-dev build-essential
  fi

  fix "Installing Python requirements from ${REQUIREMENTS_FILE}"
  if ! $SUDO python3 -m pip install -r "$REQUIREMENTS_FILE" --break-system-packages; then
    $SUDO python3 -m pip install -r "$REQUIREMENTS_FILE"
  fi
}

check_phase() {
  echo
  echo "=== Check Report ==="

  if command -v docker >/dev/null 2>&1; then
    ok "docker installed"
  else
    warn "docker missing"
  fi

  if docker compose version >/dev/null 2>&1; then
    ok "docker compose plugin available"
  else
    warn "docker compose plugin missing"
  fi

  if command -v dtc >/dev/null 2>&1; then
    ok "dtc installed"
  else
    warn "dtc missing"
  fi

  if [[ $HOST_PYTHON -eq 1 ]]; then
    if command -v python3 >/dev/null 2>&1; then
      ok "python3 installed"
    else
      warn "python3 missing"
    fi

    if command -v pip3 >/dev/null 2>&1; then
      ok "pip3 installed"
    else
      warn "pip3 missing"
    fi

    if [[ -f "$REQUIREMENTS_FILE" ]]; then
      ok "requirements file found"
    else
      warn "requirements file missing: $REQUIREMENTS_FILE"
    fi

    if command -v python3 >/dev/null 2>&1; then
      if python_module_ok websockets; then
        ok "python module 'websockets' available"
      else
        warn "python module 'websockets' missing"
      fi

      if python_module_ok spidev; then
        ok "python module 'spidev' available"
      else
        warn "python module 'spidev' missing"
      fi
    fi
  else
    info "Host Python checks skipped (Docker mode). Use --host-python to enable."
  fi

  if require_file "$ARMBIAN_ENV" "armbianEnv"; then
    local overlay_prefix overlays user_overlays
    overlay_prefix="$(get_key_value overlay_prefix)"
    overlays="$(get_key_value overlays)"
    user_overlays="$(get_key_value user_overlays)"

    if [[ "$overlay_prefix" == "sun50i-h616" ]]; then
      ok "overlay_prefix is sun50i-h616"
    else
      warn "overlay_prefix is '$overlay_prefix' (expected 'sun50i-h616')"
    fi

    if has_word "$overlays" "spidev1_0"; then
      ok "overlays contains spidev1_0"
    else
      warn "overlays does not contain spidev1_0"
    fi

    if has_word "$user_overlays" "$OVERLAY_NAME"; then
      ok "user_overlays contains $OVERLAY_NAME"
    else
      warn "user_overlays does not contain $OVERLAY_NAME"
    fi
  fi

  require_file "$DTS_FILE" "DTS source" || true

  if [[ -f "$DTBO_BOOT" ]]; then
    ok "overlay installed: $DTBO_BOOT"
  else
    warn "overlay not installed: $DTBO_BOOT"
  fi

  if getent group spi >/dev/null; then
    ok "group 'spi' exists"
  else
    warn "group 'spi' missing"
  fi

  if [[ -n "$TARGET_USER" ]] && id -nG "$TARGET_USER" 2>/dev/null | tr ' ' '\n' | grep -qx spi; then
    ok "user '$TARGET_USER' is in 'spi' group"
  else
    warn "user '$TARGET_USER' is not in 'spi' group"
  fi

  if [[ -f "$UDEV_RULE_FILE" ]] && grep -Fxq "$UDEV_RULE_LINE" "$UDEV_RULE_FILE"; then
    ok "udev rule present"
  else
    warn "udev rule missing or different"
  fi

  if [[ -e "$SPI_DEV" ]]; then
    ok "$SPI_DEV exists"
    local group mode
    group="$(stat -c '%G' "$SPI_DEV")"
    mode="$(stat -c '%a' "$SPI_DEV")"
    if [[ "$group" == "spi" ]]; then
      ok "$SPI_DEV group is spi"
    else
      warn "$SPI_DEV group is $group (expected spi)"
    fi
    if [[ "$mode" == "660" ]]; then
      ok "$SPI_DEV mode is 660"
    else
      warn "$SPI_DEV mode is $mode (expected 660)"
    fi
  else
    warn "$SPI_DEV not present (may require reboot if SPI overlay changed)"
  fi

  if [[ -f /proc/device-tree/soc/spi@5011000/status ]]; then
    local status
    status="$(tr -d '\0' </proc/device-tree/soc/spi@5011000/status || true)"
    if [[ "$status" == "okay" ]]; then
      ok "runtime SPI1 node status is okay"
    else
      warn "runtime SPI1 node status is '$status'"
    fi
  else
    warn "runtime SPI1 status node not found"
  fi

  if [[ -e /proc/device-tree/soc/spi@5011000/pinctrl-0 ]]; then
    ok "runtime SPI1 pinctrl-0 exists"
  else
    warn "runtime SPI1 pinctrl-0 missing"
  fi
}

fix_phase() {
  echo
  echo "=== Applying Fixes ==="

  if ! command -v docker >/dev/null 2>&1; then
    warn "Docker is missing. Install Docker before deploying containers."
  else
    ok "docker already installed"
  fi

  if ! docker compose version >/dev/null 2>&1; then
    warn "Docker Compose plugin is missing. Install/enable compose plugin before deployment."
  else
    ok "docker compose plugin already available"
  fi

  if ! command -v dtc >/dev/null 2>&1; then
    fix "Installing device-tree-compiler"
    $SUDO apt-get update
    $SUDO apt-get install -y device-tree-compiler
  else
    ok "dtc already installed"
  fi

  ensure_local_defaults

  if [[ ! -f "$DTS_FILE" ]]; then
    warn "Cannot compile overlay; DTS file missing: $DTS_FILE"
  else
    fix "Compiling overlay DTBO"
    dtc -@ -I dts -O dtb "$DTS_FILE" -o "$DTBO_LOCAL"

    fix "Installing overlay to /boot/overlay-user"
    $SUDO mkdir -p /boot/overlay-user
    $SUDO cp "$DTBO_LOCAL" "$DTBO_BOOT"
    NEEDS_REBOOT=1
  fi

  fix "Ensuring Armbian SPI overlay settings"
  set_key_value overlay_prefix sun50i-h616
  append_word_to_key overlays spidev1_0
  append_word_to_key user_overlays "$OVERLAY_NAME"
  NEEDS_REBOOT=1

  fix "Ensuring spi group and membership"
  $SUDO groupadd -f spi
  if [[ -n "$TARGET_USER" ]] && id "$TARGET_USER" >/dev/null 2>&1; then
    $SUDO usermod -aG spi "$TARGET_USER"
  else
    warn "Skipping usermod; target user '$TARGET_USER' is not valid"
  fi

  fix "Writing udev rule for spidev"
  echo "$UDEV_RULE_LINE" | $SUDO tee "$UDEV_RULE_FILE" >/dev/null
  $SUDO udevadm control --reload-rules
  $SUDO udevadm trigger --subsystem-match=spidev || true

  if [[ -e "$SPI_DEV" ]]; then
    fix "Applying group/mode on $SPI_DEV"
    $SUDO chgrp spi "$SPI_DEV"
    $SUDO chmod 660 "$SPI_DEV"
  else
    warn "$SPI_DEV not present yet; permissions will apply after SPI node appears"
  fi

  if [[ $HOST_PYTHON -eq 1 ]]; then
    if command -v python3 >/dev/null 2>&1; then
      local need_python=0
      if ! python_module_ok websockets; then
        need_python=1
      fi
      if ! python_module_ok spidev; then
        need_python=1
      fi

      if [[ $need_python -eq 1 ]]; then
        install_python_requirements
      else
        ok "Python modules 'websockets' and 'spidev' already available"
      fi
    else
      install_python_requirements
    fi
  else
    info "Host Python install skipped (Docker mode)."
  fi
}

host_ready_for_led_test() {
  if [[ ! -e "$SPI_DEV" ]]; then
    return 1
  fi

  if [[ ! -f /proc/device-tree/soc/spi@5011000/status ]]; then
    return 1
  fi

  local status
  status="$(tr -d '\0' </proc/device-tree/soc/spi@5011000/status || true)"
  [[ "$status" == "okay" ]] || return 1

  [[ -e /proc/device-tree/soc/spi@5011000/pinctrl-0 ]] || return 1

  return 0
}

run_led_test() {
  echo
  echo "=== LED Flash Test ==="

  if ! host_ready_for_led_test; then
    warn "Host is not ready for LED test (SPI device/runtime pinctrl/status check failed)."
    return
  fi

  if ! command -v python3 >/dev/null 2>&1; then
    warn "python3 is required for LED test but is not installed."
    return
  fi

  if ! python_module_ok spidev; then
    warn "Python module 'spidev' is required for LED test. Re-run with --host-python to auto-install."
    return
  fi

  info "Running quick LED flash test (3 flashes)."
  python3 - <<PY
import time
import spidev

SPI_BUS = ${SPI_BUS}
SPI_CS = ${SPI_CS}
SPI_SPEED = 4000000
NUM_LEDS = ${TEST_NUM_LEDS}

def encode_ws2812(colors):
    tx = []
    for (r, g, b) in colors:
        for val in (g, r, b):  # GRB order
            for i in range(8):
                tx.append(0xE0 if (val << i) & 0x80 else 0x80)
    return tx

spi = spidev.SpiDev()
spi.open(SPI_BUS, SPI_CS)
spi.max_speed_hz = SPI_SPEED

off = [(0, 0, 0)] * NUM_LEDS
red = [(50, 0, 0)] * NUM_LEDS

try:
    for _ in range(3):
        spi.xfer2(encode_ws2812(red))
        time.sleep(0.2)
        spi.xfer2(encode_ws2812(off))
        time.sleep(0.2)
finally:
    spi.xfer2(encode_ws2812(off))
    spi.close()
PY
  ok "LED flash test complete."
}

print_summary() {
  echo
  echo "=== Summary ==="
  if [[ $NEEDS_REBOOT -eq 1 ]]; then
    warn "A reboot is recommended to apply SPI overlay/user group updates."
    echo "      Run: sudo reboot"
  else
    ok "No reboot required for applied changes."
  fi

  echo
  echo "After reboot (or now if already active), quick checks:"
  echo "  ls -l ${SPI_DEV}"
  echo "  tr -d '\0' </proc/device-tree/soc/spi@5011000/status"
  echo "  test -e /proc/device-tree/soc/spi@5011000/pinctrl-0 && echo ok"
}

parse_args "$@"

check_phase

if [[ $CHECK_ONLY -eq 1 ]]; then
  echo
  echo "=== Check-Only Mode ==="
  info "No changes were applied."
  if [[ $RUN_LED_TEST -eq 1 ]]; then
    run_led_test
  fi
  exit 0
fi

fix_phase
check_phase
if [[ $RUN_LED_TEST -eq 1 ]]; then
  run_led_test
fi
print_summary
