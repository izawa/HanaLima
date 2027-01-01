#!/bin/zsh
# Build the firmware of the AtomS3 Lite (docs/32) into build/firmware/atoms3/HanaLima-AtomS3-Lite.bin, one
# file for the start of the flash. Needs ESP-IDF 6.1.1, with its environment set up:
#
#   . <ESP-IDF>/export.sh && scripts/build-firmware-atoms3.sh
#   scripts/build-firmware-atoms3.sh --update    also put it into Resources/Firmware, for the app
#   scripts/build-firmware-atoms3.sh --check     fail if the one in Resources/Firmware isn't what the sources give
set -euo pipefail
cd "${0:A:h}/.."
case ${1:-} in ""|--update|--check) ;; *) echo "Unknown option: $1" >&2; exit 2 ;; esac
: ${IDF_PATH:?Set up the environment of ESP-IDF 6.1.1 first}
out=$PWD/build/firmware/atoms3
idf=(python "$IDF_PATH/tools/idf.py" -C Firmware/esp32s3 -B "$out" -D SDKCONFIG="$out/sdkconfig")
# An old one would win over a change of sdkconfig.defaults.
rm -f "$out/sdkconfig"
$idf build
$idf merge-bin -o "$out/HanaLima-AtomS3-Lite.bin"
ls -l "$out/HanaLima-AtomS3-Lite.bin"
built=$out/HanaLima-AtomS3-Lite.bin
shipped=Resources/Firmware/HanaLima-AtomS3-Lite.bin
case ${1:-} in
    --update) /bin/cp -f $built $shipped ;;
    --check) cmp $built $shipped || { echo "$shipped is out of date. Run scripts/build-firmware-atoms3.sh --update." >&2; exit 1 } ;;
esac
