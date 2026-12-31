#!/bin/zsh
# Build the firmware of the AtomS3 Lite (docs/32) into build/firmware/atoms3/HanaLima-AtomS3-Lite.bin, one
# file for the start of the flash. Needs ESP-IDF 6.1.1, with its environment set up:
#
#   . <ESP-IDF>/export.sh && scripts/build-firmware-atoms3.sh
set -euo pipefail
cd "${0:A:h}/.."
: ${IDF_PATH:?Set up the environment of ESP-IDF 6.1.1 first}
out=$PWD/build/firmware/atoms3
idf=(python "$IDF_PATH/tools/idf.py" -C Firmware/esp32s3 -B "$out" -D SDKCONFIG="$out/sdkconfig")
# An old one would win over a change of sdkconfig.defaults.
rm -f "$out/sdkconfig"
$idf build
$idf merge-bin -o "$out/HanaLima-AtomS3-Lite.bin"
ls -l "$out/HanaLima-AtomS3-Lite.bin"
