# Headroom design

Approved by Adam on 2026-12-30.

**Why:** development work fills the disk every week, and finding what is safe to delete takes an agent session each time.

**Goal:** open the app, see what can go, clear it in a click or two. Works on any Mac (macOS 14+, Apple silicon and Intel). Looks like Apple made it.

**Never:** delete source code, documents, renders, or anything the app does not recognise. (Changed 2026-12-31, approved by Adam: files the user picks by hand may be moved to the Trash.)

## Behaviour
- Storage bar, one Free Up button, list grouped by tool.
- **Safe**: caches, old logs, temp files and build output that can be recreated. Preselected, deleted immediately (the Trash frees nothing).
- **Review**: simulators, emulators, Colima, worktrees, old Claude jobs, AI models, installed dependencies. Never preselected; each says what is lost.
- Menu bar item shows free space and warns when it is low.

## Safety rules
1. A path must sit strictly below a root named in a rule, through no symlink.
2. Build folders need proof (such as Cargo's `CACHEDIR.TAG`). Inside a repository, build folders and logs must be git-ignored with nothing tracked. Project logs outside a repository are never offered. App logs come only from `~/Library/Logs`, without crash reports.
3. In use means: open in a process, named in a process's arguments, linked from a bin folder, or used by a launch agent. A build folder is also in use while a program (not a shell or Claude session) runs from its project. `/tmp` and `/private/tmp` count as the same place. If the check fails, nothing can be deleted.
4. Anything changed in the last hour is kept, logs for a day (the Trash has no wait). Build folders used today are not preselected. Temp files wait three days from the day they arrived, and sockets are kept.
5. Worktrees go through `git worktree remove` without force. Uncommitted changes, locks, commits on no branch, files git was told not to check, and other checkouts inside all block removal. Ignored files that would be lost are named.
6. Claude job scratch folders are offered only while the job is finished, and never folders in them that hold a git checkout.
7. Data that looks like cache is not Safe: editor Local History, package stores that projects run from, and AI models go to Review. Browser profiles and login tokens inside cache folders, and Godot export credentials, are never touched. Cache folders the app does not know by name are not offered.
8. Every check runs again at the moment of deletion. An item whose warning changed since the scan is skipped, and nothing beyond what the scan showed is deleted.
9. Automatic cleaning is off until the user turns it on. It scans afresh, then deletes only plain Safe items with no warning that the user hasn't turned off: never worktrees, simulators, virtual machines or the Trash. It waits until nobody has used Headroom for ten minutes, and records its turn before it starts so a crash can't repeat it.
10. Anything on the Never Touch list, inside it or holding it is kept, at the scan and again at deletion.
11. Every deletion is added to the history in Application Support as it happens.
12. The user's own files go only to the Trash, only when picked by hand, and can be put back until it is emptied. Nothing in the Library, hidden folders, repositories' insides, photo libraries' insides or the main home folders can be picked. A file that was replaced or changed since the scan, or is in use, is kept.
13. Uninstalling matches the app's exact bundle ID or exact name only, skips files another installed app shares, and keeps everything when the app is running. Leftovers need a maker with nothing installed and a month without changes. What belongs is worked out again before moving.
14. Of identical files one always stays, unchanged since it was compared.
15. Without Full Disk Access, other apps' private folders are skipped: opening them makes macOS stop the scan and question the user.
16. Docker is pruned only when it runs on this Mac, and volumes never. Language versions that are newest, default or asked for by a project are not offered.
17. The command-line tool and its MCP server only read.

## Approaches
- **SwiftUI (picked)**: native look, small, no dependencies.
- Rust or Electron: would not feel like an Apple app.
- Mac App Store: the sandbox blocks this kind of cleanup.

Swift Package Manager plus a bundling script replaces an Xcode project: fewer files.
