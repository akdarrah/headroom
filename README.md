# Headroom

A Mac app that finds and clears the space development work eats: build folders, caches, logs, temp files, simulators, emulators and leftover worktrees.

- `./install.sh` builds a universal app and puts it in /Applications (needs Xcode).
- `scripts/build.sh` only builds, into `dist/`. The zip there runs on any Mac with macOS 14 or later.
- `swift test` runs the safety tests (set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if Xcode is not selected).
- `Headroom.app/Contents/MacOS/headroomctl [--json]` prints a read-only scan. It cannot delete.

`HEADROOM_HOME=/some/folder` points the app or CLI at a different home folder, for testing without touching real files.

The rules are in `Sources/HeadroomCore/Rules.swift`, the safety checks in `Scanner.swift`, and the design in `docs/superpowers/specs`.
