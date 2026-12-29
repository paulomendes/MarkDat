#!/bin/sh
# Waits (up to 55 s) for a running probe to finish, then shows its result line.
i=0; while pgrep -f 'Probe(AppKit|SwiftUI|Catalyst).app' >/dev/null && [ $i -lt 110 ]; do sleep 0.5; i=$((i+1)); done
pgrep -lf 'Probe(AppKit|SwiftUI|Catalyst).app'; tail -1 "$(dirname "$0")/results.jsonl"
