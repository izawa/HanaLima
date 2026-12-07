#!/bin/bash
# Compiles every module with the Swift compiler's string extraction (-emit-localized-strings) and
# prints the directory of the resulting .stringsdata files (one per source file: the exact runtime
# keys with their line and column). Used by update-strings.sh and make-ui-map.py.
#
# Kept between runs: an up-to-date build doesn't recompile, so only changed files are re-extracted.
# Delete .build/l10n to start over. A separate scratch path, so the extra flags don't invalidate
# the normal build.
set -euo pipefail

cd "$(dirname "$0")/.."
OUT="$(pwd)/.build/l10n/stringsdata"
mkdir -p "$OUT"
swift build --scratch-path "$(pwd)/.build/l10n/build" \
    -Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$OUT" >/dev/null
echo "$OUT"
