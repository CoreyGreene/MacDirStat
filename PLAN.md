# Winderstat (working name)

A native macOS disk-usage visualizer in the spirit of WinDirStat: scan a disk, draw a treemap of colored blocks sized by space used, click to drill in, and clean up safely.

Built by us, guided by you. No App Store, no sandbox, no $3.

---

## Why build our own

| Existing tool | Notes |
|---|---|
| GrandPerspective | Closest treemap match. $3 on the App Store, but also **free on SourceForge** (non-sandboxed build). Good, but dated and basic. |
| DaisyDisk | Polished sunburst view, ~$10. |
| OmniDiskSweeper | Free sorted list, no visualization. |
| Disk Inventory X | WinDirStat clone, largely unmaintained. |
| System Settings → Storage | Vague categories, and hides things like "System Data". |

**About the App Store:** App Store apps must run in Apple's sandbox, which means they can only scan folders you hand them and can't see protected areas. Distributing outside the store, like we'd do, means the app can request **Full Disk Access** and see everything.

What none of these do well: **honest APFS accounting** (snapshots, clones, purgeable space), **change over time**, and **explaining what things are**. That's our angle.

---

## Tech stack

- **Swift + SwiftUI**: native macOS app
- **Scanner**: `getattrlistbulk` (bulk file-info calls), run on several folders at once with Swift concurrency
- **Treemap drawing**: SwiftUI `Canvas` to start, then Metal once it gets slow on big scans
- **Live updates**: FSEvents (macOS change notifications) to refresh changed folders without a full rescan
- **Storage of past scans**: SQLite or compact binary snapshots
- **Distribution**: Developer ID signing + notarization ($99/year Apple developer account), or unsigned for personal use only

---

## The hard parts

### 1. Getting the numbers right (hardest)
macOS uses the APFS disk format, which makes "how big is this?" tricky:
- **Clones:** duplicated files share disk space until one is changed. A plain sum over-counts.
- **Local Time Machine snapshots and purgeable space:** use real space but aren't files you can walk.
- **Firmlinks:** the system and data disks are linked together, so a naive scan counts `/System/Volumes/Data` twice.
- **Hard links:** count once. **Symlinks:** don't follow, to avoid loops.
- **Compressed and sparse files:** logical size ≠ size on disk. Show both.
- **iCloud / Dropbox placeholders:** show a size but use no local space. Never read their contents (it starts a download).

The goal is for our total to reconcile with `df` and Finder, with the difference explained ("12 GB in local snapshots").

### 2. Permissions
- Without Full Disk Access, Mail, Messages, Safari and parts of `~/Library` get silently skipped.
- Detect blocked folders and show them ("3 folders couldn't be read"), with a button that opens the right System Settings pane.

### 3. Scan speed
- 1–5 million files on a typical Mac. Target: a full home folder in under 10 seconds.
- Show results as they come in, not after the scan finishes.

### 4. Drawing millions of rectangles
- Squarified treemap layout (a well-known algorithm).
- Skip blocks smaller than a pixel, merge tiny files into "N small files" blocks.
- Keep the in-memory tree compact (structs and arrays, not one object per file) to stay under ~500 MB on huge disks.

### 5. Deleting safely
- Always move to Trash, never erase directly.
- Block system paths (SIP-protected areas and `/System`).
- Extra warning for anything under `~/Library`.

---

## Neat feature ideas

### Core
- **Treemap with cushion shading** (the WinDirStat look), colored by file type.
- **Sidebar tree** sorted by size, synced with the treemap: click one, it highlights the other.
- **Extension legend**: ".mov — 84 GB — 312 files", click to highlight them all.
- **Breadcrumb zoom**: double-click a block to drill in, and go back up.

### Differentiators
- **"What grew?" diff**: save scans and compare them. "Since last Tuesday: +18 GB, mostly `~/Library/Developer/Xcode/DerivedData`."
- **Honest disk bar**: one bar that splits used space into files / snapshots / purgeable / system / unreadable, so the numbers finally add up.
- **"What is this?" explanations**: a built-in list of known folders (Xcode DerivedData, simulator runtimes, Docker.raw, npm/pip/Homebrew caches, iOS backups, Photos library, Messages attachments) saying what each one is and whether it's safe to clear.
- **Developer junk finder**: find `node_modules`, `.venv`, `target/`, `build/`, `DerivedData` across all repos, sorted by size and last-modified date. Great fit for your `~/Documents/repos`.
- **Duplicate finder**: match by size first, then hash, and spot APFS clones (which are *not* wasted space).
- **Stale files lens**: color by last-opened date instead of type, to find big things you haven't touched in a year.
- **Menu bar mini-mode**: free space plus a warning when something grows fast.
- **Ask Claude**: right-click → "What is this and can I delete it?" (optional; send only paths and sizes, never file contents).

### Polish
- Quick Look preview on spacebar.
- "Reveal in Finder" and "Copy path".
- Exclude list (skip external drives, Time Machine volumes, network shares).
- Export a scan as CSV or JSON.
- Dark mode, adjustable color palettes.

---

## Status

**Phase 1: done (2026-11-21).** Folder picker (menu, ⌘O, drag-and-drop), size-sorted outline list, squarified treemap with hover, select and zoom, plus status bar. Totals match `du` exactly. See README.md.

## Suggested build order

1. **Scanner CLI**: walk a folder, print the top 20 largest folders. Check totals against `du -sh`. *(First session.)*
2. **APFS correctness**: hard links, firmlinks, clones, physical vs logical size, iCloud placeholders. Reconcile with `df`.
3. **Basic SwiftUI app**: folder picker, sidebar tree sorted by size.
4. **Treemap view**: squarified layout drawn in `Canvas`, click to select, double-click to zoom.
5. **Full Disk Access flow**: detection, onboarding screen, list of unreadable folders.
6. **Safe delete**: Trash, protected paths, confirmation.
7. **Saved scans + "What grew?" diff.**
8. **"What is this?" knowledge base + developer junk finder.**
9. **Performance pass**: Metal drawing, memory tuning, FSEvents live refresh.
10. **Signing and notarization** (only if you want to share it).

Each step is a good size for one session with spare usage.

---

## Open decisions

- Name (placeholder: Winderstat)
- Minimum macOS version (suggest macOS 14+ for modern SwiftUI)
- Personal-only (unsigned) or shareable (signed and notarized)?
- Open source on GitHub?
