#!/bin/zsh
# Build the firmware of the HanaLima boards (docs/30) into build/firmware/<board>, and run its tests on the Mac.
#
#   PICO_SDK_PATH=<Pico SDK 2.3.1, with its lib/tinyusb> scripts/build-firmware.sh
#   scripts/build-firmware.sh --test      only the tests; needs neither the SDK nor an Arm compiler
#   scripts/build-firmware.sh --update    also put the firmware into Resources/Firmware, for the app
#   scripts/build-firmware.sh --check     fail if the one in Resources/Firmware isn't what the sources give
set -euo pipefail
cd "${0:A:h}/.."
case ${1:-} in ""|--test|--update|--check) ;; *) echo "Unknown option: $1" >&2; exit 2 ;; esac
mkdir -p build/firmware
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -I Firmware/common \
    Firmware/test/{bus,test}.c Firmware/common/{frame,i2c,inputs,led,protocol,status}.c -o build/firmware/test
build/firmware/test Firmware/test/vectors.txt
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -I Firmware/common -I Firmware/rp2040/part \
    Firmware/test/part_test.c Firmware/rp2040/part/part.c Firmware/common/i2c.c -o build/firmware/part_test
build/firmware/part_test
[[ ${1:-} == --test ]] && exit
: ${PICO_SDK_PATH:?Set it to a Pico SDK 2.3.1}
for header in Firmware/rp2040/boards/*.h; do
    board=${header:t:r}
    cmake --fresh -S Firmware/rp2040 -B build/firmware/$board -G Ninja -DCMAKE_BUILD_TYPE=Release -DPICO_BOARD=$board -DPICO_SDK_PATH="$PICO_SDK_PATH" > /dev/null
    cmake --build build/firmware/$board --clean-first
done
ls -l build/firmware/*/*.uf2
built=build/firmware/hanalima_zero/hanalima_zero.uf2
shipped=Resources/Firmware/HanaLima-RP2040-Zero.uf2
case ${1:-} in
    --update) /bin/cp -f $built $shipped ;;
    --check) cmp $built $shipped || { echo "$shipped is out of date. Run scripts/build-firmware.sh --update." >&2; exit 1 } ;;
esac
