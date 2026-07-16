# Hardware Setup (Armbian + Orange Pi Zero 2W)

This is the exact setup that made the SPI LED strip work on this host.

## Hardware wiring used

- Board: Orange Pi Zero 2W (Armbian)
- LED strip: WS2812-style over SPI encoding
- Connections:
  - 5V -> LED strip 5V
  - GND -> LED strip GND
  - PH7 -> LED strip data in (DIN)

Notes:

- Data line must go to DIN, not DOUT.
- Ground must be shared between board and LED power source.

## Armbian overlay settings

Use this in /boot/armbianEnv.txt:

- overlay_prefix=sun50i-h616
- overlays=spidev1_0

Do not use spi-spidev for this specific setup. On this image it exposed a node but did not produce the expected working behavior for this pin path.

## Why a custom overlay was needed

On this Armbian/kernel combination, spidev1_0 created /dev/spidev1.0 but SPI1 pinctrl was not applied by default.

Fix was to add a user overlay that forces pinctrl-0 for SPI1:

- &spi1_pins
- &spi1_cs0_pin

The source file is included in this folder as:

- spi1-pinctrl-fix.dts

## Build and install the user overlay

1. Compile:

   dtc -@ -I dts -O dtb /home/stef/LVA_LED/spi1-pinctrl-fix.dts -o /home/stef/LVA_LED/spi1-pinctrl-fix.dtbo

2. Install:

   sudo mkdir -p /boot/overlay-user
   sudo cp /home/stef/LVA_LED/spi1-pinctrl-fix.dtbo /boot/overlay-user/

3. Enable in /boot/armbianEnv.txt:

   user_overlays=spi1-pinctrl-fix

4. Reboot.

## SPI permissions and user groups

Run once:

- sudo groupadd -f spi
- sudo usermod -aG spi $USER
- echo 'SUBSYSTEM=="spidev", GROUP="spi", MODE="0660"' | sudo tee /etc/udev/rules.d/99-spi-permissions.rules >/dev/null
- sudo udevadm control --reload-rules
- sudo udevadm trigger --subsystem-match=spidev
- sudo chgrp spi /dev/spidev1.0
- sudo chmod 660 /dev/spidev1.0

Then log out/in (or reboot), or run newgrp spi in the current shell.

## Software dependencies (runtime)

- Docker deployment: no host pip install is needed for app dependencies. The container installs requirements, including websockets and spidev.
- Bare-metal Python deployment: install runtime packages from this repo:

   pip3 install -r /home/stef/LVA_LED/requirements.txt

   This includes websockets and spidev.

## Verification checklist

1. Device exists:

   ls -l /dev/spidev1.0

2. Device permissions:

   Should show group spi and mode rw for group.

3. Runtime node state:

   tr -d '\0' </proc/device-tree/soc/spi@5011000/status

4. Runtime pinctrl presence:

   test -e /proc/device-tree/soc/spi@5011000/pinctrl-0 && echo ok

5. LED test script in this repo works and flashes LEDs.
