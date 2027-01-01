# Headroom

A Mac app that finds and clears the space development work eats: build folders, caches, logs, temp files, simulators, emulators and leftover worktrees.

- **Clean Up:** safe items are selected for you, the rest say what you'd lose. Ask for an amount, or let it clean on a schedule (off by default).
- **Disk Map, Large Files, Duplicates, Apps:** see what fills the disk and move your own files, extra copies or whole apps to the Trash. Put Back undoes it.
- **History** lists everything it removed. **Never Touch** folders are left alone.


- `./install.sh` builds a universal app and puts it in /Applications (needs Xcode).
- `scripts/build.sh` only builds, into `dist/`. The app needs macOS 14 or later. It is signed for development but not notarized, so on another Mac run `./install.sh` there; a downloaded copy would be blocked until there is a Developer ID certificate.
- `swift test` runs the safety tests (set `DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer` if Xcode is not selected).
- `Headroom.app/Contents/MacOS/headroomctl [--json]` prints a read-only scan. Also `--map`, `--apps` and `--duplicates`. It cannot delete.
- `claude mcp add --scope user headroom -- /Applications/Headroom.app/Contents/MacOS/headroomctl mcp` lets Claude Code read the scans.
- `HEADROOM_ID=com.example.test scripts/build.sh` builds a test copy with its own settings.

`HEADROOM_HOME=/some/folder` points the app or CLI at a different home folder, for testing without touching real files.

The rules are in `Sources/HeadroomCore/Rules.swift`, the safety checks in `Sweeper.swift`, and the design in `docs/superpowers/specs`.
