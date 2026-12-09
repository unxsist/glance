#!/usr/bin/env bash
# Totals of an XCTest log from `swift test` (one "All tests" suite per test bundle).
awk '/Test Suite .All tests. (passed|failed)/ { getline; print }' "$1" |
    awk '{ t += $2; for (i = 1; i <= NF; i++) { if ($i == "skipped") s += $(i-2); if ($i ~ /^failures?$/) f += $(i-1) } }
         END { printf "%d tests in %d bundles, %d skipped, %d failures\n", t, NR, s, f }'
