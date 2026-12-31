# Headroom

A Mac app that finds and clears the space development work eats: build folders, caches, logs, temp files, simulators, emulators and leftover worktrees.

- `./install.sh` builds a universal app and puts it in /Applications (needs Xcode).
- `scripts/build.sh` only builds, into `dist/`. The app needs macOS 14 or later. It is signed for development but not notarized, so on another Mac run `./install.sh` there; a downloaded copy would be blocked until there is a Developer ID certificate.
- `swift test` runs the safety tests (set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if Xcode is not selected).
- `Headroom.app/Contents/MacOS/headroomctl [--json]` prints a read-only scan. It cannot delete.

`HEADROOM_HOME=/some/folder` points the app or CLI at a different home folder, for testing without touching real files.

The rules are in `Sources/HeadroomCore/Rules.swift`, the safety checks in `Sweeper.swift`, and the design in `docs/superpowers/specs`.
