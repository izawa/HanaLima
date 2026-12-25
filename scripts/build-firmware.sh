#!/bin/zsh
# Build the firmware of the HanaLima boards (docs/30) into build/firmware/<board>, and run its tests on the Mac.
#
#   PICO_SDK_PATH=<Pico SDK 2.3.1, with its lib/tinyusb> scripts/build-firmware.sh
#   scripts/build-firmware.sh --test      only the tests; needs neither the SDK nor an Arm compiler
set -euo pipefail
cd "${0:A:h}/.."
mkdir -p build/firmware
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -I Firmware/src \
    Firmware/test/{bus,test}.c Firmware/src/{frame,i2c,inputs,led,protocol,status}.c -o build/firmware/test
build/firmware/test Firmware/test/vectors.txt
cc -std=c11 -Wall -Wextra -Werror -fsanitize=address,undefined -I Firmware/src -I Firmware/part \
    Firmware/test/part_test.c Firmware/part/part.c Firmware/src/i2c.c -o build/firmware/part_test
build/firmware/part_test
[[ ${1:-} == --test ]] && exit
: ${PICO_SDK_PATH:?Set it to a Pico SDK 2.3.1}
for header in Firmware/boards/*.h; do
    board=${header:t:r}
    cmake -S Firmware -B build/firmware/$board -G Ninja -DCMAKE_BUILD_TYPE=Release -DPICO_BOARD=$board -DPICO_SDK_PATH="$PICO_SDK_PATH" > /dev/null
    cmake --build build/firmware/$board
done
ls -l build/firmware/*/*.uf2
