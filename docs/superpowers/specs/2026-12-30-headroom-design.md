# Headroom design

Approved by Adam on 2026-12-30.

**Why:** development work fills the disk every week, and finding what is safe to delete takes an agent session each time.

**Goal:** open the app, see what can go, clear it in a click or two. Works on any Mac (macOS 14+, Apple silicon and Intel). Looks like Apple made it.

**Never:** delete source code, documents, renders, or anything the app does not recognise.

## Behaviour
- Storage bar, one Free Up button, list grouped by tool.
- **Safe**: caches, old logs, temp files and build output that can be recreated. Preselected, deleted immediately (the Trash frees nothing).
- **Review**: simulators, emulators, Colima, worktrees, old Claude jobs, AI models, installed dependencies. Never preselected; each says what is lost.
- Menu bar item shows free space and warns when it is low.

## Safety rules
1. A path must sit strictly below a root named in a rule, through no symlink.
2. Build folders need proof (such as Cargo's `CACHEDIR.TAG`) and must be git-ignored with no tracked files.
3. Anything open in a process, named in a process's arguments, linked from a bin folder or used by a launch agent is in use and is kept. If that check fails, nothing can be deleted.
4. Anything changed in the last hour is kept. Build folders used today are not preselected. Temp files wait three days.
5. Worktrees go through `git worktree remove` without force. Uncommitted changes, locks, or detached commits on no branch block removal.
6. Every check runs again at the moment of deletion.

## Approaches
- **SwiftUI (picked)**: native look, small, no dependencies.
- Rust or Electron: would not feel like an Apple app.
- Mac App Store: the sandbox blocks this kind of cleanup.

Swift Package Manager plus a bundling script replaces an Xcode project: fewer files.
