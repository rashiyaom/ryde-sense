#!/bin/sh
set -eu

DIR=$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)
PORT=${1:-/dev/cu.usbmodem101}

echo "Verifying firmware SHA-256 checksums..."
(cd "$DIR" && shasum -a 256 -c SHA256SUMS.firmware.txt)

echo "Flashing original AeroSync WatchOS firmware (bootloader + partitions + otadata + app0) to $PORT..."
esptool --chip esp32s3 --port "$PORT" --baud 921600 \
  write-flash --flash-mode dio --flash-freq 80m --flash-size 16MB \
  0x00000 "$DIR/bootloader.bin" \
  0x08000 "$DIR/partitions.bin" \
  0x0e000 "$DIR/otadata.bin" \
  0x10000 "$DIR/app0.bin"
