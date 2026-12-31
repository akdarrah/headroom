#!/bin/bash
# Builds Headroom and installs it in /Applications.
set -euo pipefail
cd "$(dirname "$0")"
scripts/build.sh
osascript -e 'quit app id "com.akdarrah.headroom"' 2>/dev/null || true
rm -rf /Applications/Headroom.app
ditto dist/Headroom.app /Applications/Headroom.app
open /Applications/Headroom.app
