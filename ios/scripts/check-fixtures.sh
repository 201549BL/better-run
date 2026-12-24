#!/bin/bash
set -euo pipefail

fixture_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
fixture_scratch="$(mktemp -d /private/tmp/better-run-fixtures.XXXXXX)"
trap 'rm -rf "$fixture_scratch"' EXIT
cd "$fixture_root"
swiftc -swift-version 6 -parse-as-library Recorder/Sources/RecorderCore/*.swift \
    scripts/GenerateFixtures.swift -o "$fixture_scratch/generate"
"$fixture_scratch/generate" "$fixture_scratch/fixtures"
diff -r Recorder/Tests/Fixtures "$fixture_scratch/fixtures"
echo 'PASS: checked-in fixtures match production Swift export, SHA-256 and calculation version.'
