#!/bin/bash
# Measure what the menu bar icon's backup breathing costs per frame.
#
#   ./bench.sh                    # idle floor, then SwiftUI and AppKit at 4 Hz
#   ./bench.sh swiftui --hz 20    # one mode, any rate
#   ./bench.sh swiftui --rounds 4 --churn fullscreen --churn-count 10
#       # repeat something the app lives through between measured rounds
#       # (appearance or fullscreen) to see whether it makes a frame dearer
#
# Each run puts a real icon in the menu bar for a few seconds. Close the
# menu bar's own menus while it runs; a tracked menu pauses status item
# redraws and the numbers come out low. See Sources/Bench/main.swift.
set -euo pipefail
cd "$(dirname "$0")"

OUT="build/bench"
mkdir -p "$OUT"
swiftc -O -swift-version 6 -target arm64-apple-macos14.0 \
    Sources/Icon/*.swift Sources/Bench/main.swift \
    -o "$OUT/bench"

if [ $# -gt 0 ]; then
    "$OUT/bench" "$@"
else
    for mode in idle swiftui appkit; do "$OUT/bench" "$mode" --hz 4; done
fi
