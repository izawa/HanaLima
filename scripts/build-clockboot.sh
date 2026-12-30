#!/bin/bash
# Builds the program that boots a guest with a clock of its own (docs/36) and puts it, as base64, into
# Sources/LimaKit/ClockBootProgram.swift.
#
#   scripts/build-clockboot.sh           needs Xcode's clang and an LLD: rustup's, or `brew install lld`
#   scripts/build-clockboot.sh --check   fails if the committed program isn't what the sources give
set -euo pipefail
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -r "$OUT"' EXIT
if command -v lld-link >/dev/null; then LINK=(lld-link)
else
    LLD="$(ls "$HOME"/.rustup/toolchains/*/lib/rustlib/*/bin/rust-lld 2>/dev/null | tail -1)"
    [[ -n "$LLD" ]] || { echo "No LLD found. Install one with: brew install lld" >&2; exit 1; }
    LINK=("$LLD" -flavor link)
fi
xcrun clang -target aarch64-unknown-windows -ffreestanding -fshort-wchar -fno-stack-protector -mno-stack-arg-probe \
    -Os -Wall -Wno-deprecated-non-prototype -Werror -c Driver/ClockBoot/clockboot.c -o "$OUT/clockboot.obj"
"${LINK[@]}" /subsystem:efi_application /entry:efi_main /nodefaultlib /Brepro "/out:$OUT/clockboot.efi" "$OUT/clockboot.obj"
{
    echo "// Made by scripts/build-clockboot.sh from Driver/ClockBoot. Don't edit."
    echo "enum ClockBootProgram {"
    echo '    static let base64 = """'
    base64 -b 100 -i "$OUT/clockboot.efi" | sed 's/^/        /'
    echo '        """'
    echo "}"
} > "$OUT/program.swift"
TARGET=Sources/LimaKit/ClockBootProgram.swift
if [[ "${1:-}" == --check ]]; then
    cmp "$OUT/program.swift" "$TARGET" || { echo "$TARGET is out of date. Run scripts/build-clockboot.sh." >&2; exit 1; }
else
    cp "$OUT/program.swift" "$TARGET"
    ls -l "$OUT/clockboot.efi"
fi
