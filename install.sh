#!/bin/bash
# Builds Headroom and installs it in /Applications.
set -euo pipefail
cd "$(dirname "$0")"
scripts/build.sh
osascript -e 'quit app id "com.akdarrah.headroom"' 2>/dev/null || true
# Opening too soon only brings up the copy that is closing.
for _ in {1..50}; do pgrep -qf /Applications/Headroom.app/Contents/MacOS/Headroom || break; sleep 0.2; done
rm -rf /Applications/Headroom.app
ditto dist/Headroom.app /Applications/Headroom.app
open /Applications/Headroom.app
