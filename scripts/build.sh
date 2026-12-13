#!/bin/bash
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

# Compilation needs the simulator SDK, not a booted runtime or a device UUID.
xcodebuild -project LyngView.xcodeproj -scheme LyngView \
    -configuration Debug -destination 'generic/platform=tvOS Simulator' \
    -derivedDataPath .build CODE_SIGNING_ALLOWED=NO build
