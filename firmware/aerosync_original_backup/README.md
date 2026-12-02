# Original AeroSync WatchOS Firmware Backup

Captured from ESP32-S3 watch (`MAC: 28:84:85:90:c8:38`, 32 MB Quad Flash, 8 MB PSRAM) via `/dev/cu.usbmodem101`.

## Files

- `aerosync-watch-c838-full-32mb.bin` — Full 32 MB (`0x00000000`–`0x02000000`) raw flash backup (`33,554,432` bytes).
- `bootloader.bin` (`0x00000`, 32 KB) — Second-stage bootloader (valid SHA-256 image footer).
- `partitions.bin` (`0x08000`, 4 KB) — Partition table (`nvs` 20 KB, `otadata` 8 KB, `app0` 6 MB, `spiffs` 9.875 MB, `coredump` 64 KB).
- `nvs.bin` (`0x09000`, 20 KB) — Device-specific NVS (RF calibration, BLE IRK, watch settings).
- `otadata.bin` (`0x0e000`, 8 KB) — OTA boot slot selector.
- `app0.bin` (`0x10000`, 6 MB) — Original AeroSync WatchOS application binary (valid SHA-256 image footer).
- `spiffs.bin` (`0x610000`, 9.875 MB) — LittleFS data partition.
- `coredump.bin` (`0xff0000`, 64 KB) — Coredump partition.
- `SHA256SUMS.firmware.txt` — SHA-256 checksums for the tracked firmware artifacts (`bootloader.bin`, `partitions.bin`, `otadata.bin`, `app0.bin`).
- `SHA256SUMS.txt` — Local SHA-256 checksums including the full 32 MB backup and device-specific partitions (ignored by git).

## Flash onto another watch

To flash the clean firmware onto your second Waveshare ESP32-S3-Touch-AMOLED-2.06 watch (without overwriting its RF calibration / BLE keys from `nvs.bin`):

```sh
./firmware/aerosync_original_backup/flash_aerosync.sh /dev/cu.usbmodem101
```
