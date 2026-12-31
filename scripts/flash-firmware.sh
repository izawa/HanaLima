#!/bin/zsh
# Write the firmware of build/firmware to a board, which stays plugged in (docs/30).
#
#   scripts/flash-firmware.sh /dev/cu.usbmodem…    a board that runs HanaLima's firmware: its own again
#   scripts/flash-firmware.sh hanalima_zero        a board that already waits for its first one
#   scripts/flash-firmware.sh hanalima_test_part   the same, for the part of the tests
#
# A board that waits may also be a disk, RPI-RP2. If it restarts while macOS has that mounted, macOS
# warns about it, and after some 16 times it no longer sees the board until the Mac restarts. So
# nothing is written before the disk is unmounted.
set -euo pipefail
cd "${0:A:h}/.."
port=
board=${1:?Which board? A port, or the name of a firmware}
if [[ $board == /dev/* ]]; then
    port=$board
    [[ -c $port ]] || { echo "There is no $port." >&2; exit 1 }
    # A board with the firmware of another kind would drive pins that parts are wired to.
    kind=$(ioreg -r -c IOUSBHostDevice -l -a | python3 -I -c '
import plistlib, sys
def find(node, version):
    if node.get("IOObjectClass") == "IOUSBHostDevice":
        name = node.get("USB Product Name")
        version = node["bcdDevice"] >> 8 if name == "HanaLima Board" else "part" if name == "HanaLima Test Part" else None
    if version and node.get("IOCalloutDevice") == sys.argv[1]: yield version
    for child in node.get("IORegistryEntryChildren", []): yield from find(child, version)
kinds = {kind for device in plistlib.loads(sys.stdin.buffer.read()) for kind in find(device, None)}
if len(kinds) == 1: print(*kinds)
' "$port")
    [[ -n $kind ]] || { echo "$port isn't a HanaLima board." >&2; exit 1 }
    if [[ $kind == part ]]; then
        board=hanalima_test_part
    else
        header=$(grep -l "^#define BOARD_KIND $kind\$" Firmware/rp2040/boards/*.h) || { echo "Unknown kind of board: $kind" >&2; exit 1 }
        board=${header:t:r}
    fi
fi
firmware=(build/firmware/*/$board.uf2(N))
[[ $#firmware == 1 ]] || { echo "Run scripts/build-firmware.sh first." >&2; exit 1 }

if [[ -n $port ]]; then
    # The board may be gone before stty is done, which it then takes for a failure. If the port
    # stays, a board that waits would be another one.
    stty -f "$port" 1200 || true
    for _ in {1..20}; do [[ -e $port ]] || break; sleep 0.1; done
    [[ ! -e $port ]] || { echo "$port is still there." >&2; exit 1 }
fi
for _ in {1..20}; do
    picotool info > /dev/null 2>&1 && break
    sleep 0.5
done
picotool info > /dev/null || exit 1

# macOS may still be mounting it.
sleep 2
for volume in /Volumes/RPI-RP2*(N); do
    [[ -r $volume/INFO_UF2.TXT ]] || { echo "$volume isn't a board; leaving it alone." >&2; exit 1 }
    diskutil unmount "$volume"
done
[[ -z $(echo /Volumes/RPI-RP2*(N)) ]] || { echo "RPI-RP2 is still mounted." >&2; exit 1 }
picotool load -v -x "$firmware"
