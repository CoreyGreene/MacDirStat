# MacDirStat Roadmap

Each phase ends with something you can use, not just plumbing. Phases are split into **sessions**: chunks that fit in a spare-usage block at the end of a week. Each one is finished, tested and committed on its own.

| Phase | Theme | You get | Sessions |
|---|---|---|---|
| 1 ✅ | Foundation | Pick a folder, see sizes, see a treemap | done |
| 2 | Trustworthy numbers | Faster scans, honest APFS totals, whole-disk scan | 3 |
| 3 | Safe cleanup | Delete from the app (to Trash), with undo | 2 |
| 4 | Change over time | "What grew since last week?" | 3 |
| 5 | Know what you're looking at | "What is this? Safe to delete?" and the dev junk finder | 3 |
| 6 | Speed & polish | WinDirStat-style cushions, live updates, search | 3–4 |
| 7 | Always-on | Menu bar mini-mode, low-space and growth alerts | 2 |
| 8 | Share it (optional) | Signed app, real name, public repo | 2 |

The order is deliberate: **2 before 3** because you shouldn't delete based on numbers you can't trust. **2 before 4** because comparing scans needs fast scans and stable data. **4 before 7** because alerts need history.

---

## How we work each session

1. **Branch per phase:** `phase-2-numbers`, etc. Merge to `main` when the phase is done.
2. **Start of session:** I read ROADMAP.md, note where we are, and tell you the plan for the session before writing code. You steer.
3. **Verify, don't assume:** every change is checked with
   - `swift test`: automated tests against a fixture folder (added in Phase 2),
   - `--scan` checked against `du` / `df`,
   - `--render` to a PNG for anything visual,
   - you clicking through the real app (I can't screenshot the window from the terminal).
4. **End of session:** commit, push, tick the box below, and write a "next up" line so the next session starts cold without re-explaining.

Decisions marked **🧭 You decide** are ones I'll bring to you, not make on my own.

---

## Phase 2: Trustworthy numbers

**Goal:** the numbers are right on a real Mac, including the APFS cases, and a whole-disk scan is fast.

### Session 2.1: Test harness + faster scanner ✅ (2026-11-21)
- [x] `swift test` target with a **fixture builder**: plain files, hard links, a symlink loop, a sparse file, an APFS clone, an unreadable folder, 60-deep nesting, 5,000-file folder, unicode names. 15 tests.
- [x] Scanner switched to **`getattrlistbulk`**, run **in parallel** on all 18 cores via a shared folder queue.
- [x] Modified and accessed dates recorded per item.
- [x] Phase 1 scanner kept as `POSIXScanner`, the reference the fast one is checked against (`--engine posix`, `--bench`).
- [x] **Found and fixed:** in a parallel scan, which hard-link name got charged the size changed from run to run. Now always charged to the alphabetically-first path, so scans are comparable (needed for Phase 4).
- **Result:** all tests pass. Opt-in real-folder test: ~887k unchanged files across `/Applications`, `/Library`, `~/Library`, `/usr`, `/opt` and `repos` match the reference exactly, and totals match `du -sk`.

  | Folder (warm cache, median of 5) | Reference | Fast | Speed-up |
  |---|---|---|---|
  | `~/Documents/repos` (292k files) | 2.59 s | 0.33 s | **7.8×** |
  | `/Applications` (364k files) | 2.94 s | 0.44 s | **6.8×** |
  | `/usr` | 0.095 s | 0.026 s | 3.6× |
  | `~/Library` | 2.15 s | 1.23 s | 1.7× ⚠️ |

  ⚠️ `~/Library` is limited by macOS privacy checks, not the scanner: `Group Containers` holds 3 readable files but 108 protected folders, at ~9 ms each in the system's permission check. Session 2.3 (Full Disk Access) should mostly remove that.

### Session 2.2: APFS honesty ✅ (2026-11-21)
- [x] **Reclaimable size** for every file and folder: the space deleting it would actually free.
  - Unedited clones free nothing on their own. A folder holding a *whole* clone family (or every name of a hard link) gets one copy back.
  - Reads APFS's private size, clone ID, clone family count and "may share blocks" flag.
- [x] **Size by** switch in the toolbar: **On Disk** (like `du`) · **Reclaimable** · **File Size** (like Finder). Drives the list, the treemap, the breadcrumb and the hover bar.
- [x] Treemap: **striped** blocks share most of their space with clones. **Dimmed + striped** blocks are iCloud-only. Legend and tooltips explain both.
- [x] Fixture gained a clone family, an edited clone and a family split across folders. 23 tests.
- **Found along the way** (each by comparing against the reference scanner on real folders):
  - Private size is costly when 18 threads ask at once. The fast scanner now asks only for flagged files that aren't unedited clones (/Applications stayed at about 0.45 s instead of 1.5 s).
  - APFS reports private = 0 for **compressed** files and **resource-fork** data (e.g. a custom `Icon\r`), though nothing is shared. Both are handled.
  - The sealed **system volume** (`/usr`, `/System`) is read-only, so its reclaimable size is 0.
- **Result:** about 1.1M unchanged files across `/Applications`, `/Library`, `~/Library`, `/usr`, `/opt`, `/System/Library/Frameworks` and `repos` match the reference exactly, reclaimable size included.
- **Real-world payoff:** `model-bench` is **95 GB on disk but only about 5 GB reclaimable**. Every test is an APFS clone of `results/base-…` (2 × 2.44 GB). `repos` overall: 163 GB on disk, about 60 GB reclaimable.
- Known limit: an *edited* clone gets a new clone ID, so it can't be linked back to its family. A folder whose family has an edited member *outside* it may look slightly more reclaimable than it is.

### Session 2.3: Whole-disk scan + the honest disk bar ✅ (2026-11-21)
- [x] **Scan Macintosh HD:** walks the Data volume (`/System/Volumes/Data`) directly, so firmlinked folders aren't counted twice. Paths display as `/Users/…` (read from `/usr/share/firmlinks`). Picking `/` scans the Data volume.
- [x] **Disk bar** across the top, from `diskutil apfs list`: *your scan · rest of Data (or "not seen by scan") · macOS · system support volumes (Preboot, VM, Recovery, Update) · APFS overhead · free*, plus the purgeable amount. Slices always sum to the disk's capacity, and every slice's tooltip explains it.
- [x] **Full Disk Access** check (opening the privacy database) and a banner: Open Settings, Check Again, Relaunch, Not Now.
- [x] CLI: `--disk [folder] [--png out.png]` prints and renders the bar. 29 tests, including diskutil parsing, slices summing to capacity, firmlink mapping, and a live check against `df`.
- **Verified on this Mac:**
  - Whole-disk scan: **1.18M items in 4.0 s** (busy machine), **228 MB** of memory.
  - On-disk total within **7 MB of `du -skx`** (0.0015%, live churn). Same 682 unreadable folders as `du`.
  - Data volume: diskutil 456.1 GB = `df` 456.09 GB. Container overhead 207 MB.
- **What the bar shows:** 393 GB of files (clones once) · **63 GB not seen** (mostly the ~685 folders blocked without Full Disk Access; the Data volume has no snapshots) · macOS 14 GB · support volumes 38 GB (**Preboot 20 GB**, VM 13 GB) · 486 GB free (+14 GB purgeable).
- 🧭 Decided for now: keep folder-first, with a prominent **Scan Macintosh HD** button. Easy to flip later.
- ✅ **Full Disk Access confirmed working** by you on 2026-11-21. Note: the build is ad-hoc signed, so macOS will likely forget the grant after each rebuild. A stable self-signed certificate would fix that (see below).

### Session 2.4 (small follow-up): stable code signing
- [ ] Sign `build-app.sh` builds with a local self-signed "MacDirStat Dev" certificate, so Full Disk Access survives rebuilds.

---

## Phase 3: Safe cleanup

**Goal:** act on what you find, without ever losing something by accident.

### Session 3.1: Move to Trash ✅ (2026-11-21)
- [x] Right-click → **Move to Trash…** in the list and the treemap, or **⌘⌫** on the selection. Uses `FileManager.trashItem`; nothing is ever permanently deleted.
- [x] **Confirmation sheet:**
  - each item with its path and size
  - warnings with an "I've read the warnings" checkbox that must be ticked first
  - what won't be moved, and why
  - "Emptying the Trash would free about X", with the clone/hard-link difference spelled out
- [x] **Guard rails** (`DeletionPolicy`), judged on the familiar path:
  - **Blocked:** `/System`, `/usr` (except `/usr/local`), `/bin`, `/sbin`, `/private`; read-only volumes; items already in the Trash; the scanned folder itself; standard folders (Home, Desktop, Documents, Downloads, `~/Library`, `/Applications`, `/Library`, `/Users`…).
  - **Warnings:** `~/Library`, `/Library`, **iCloud Drive** (removes it on all devices), apps, **git repositories**, anything changed in the last 24 hours.
- [x] **Update in place** (`TreeEditor`): sizes subtracted up the tree. If the Trash is inside the scan, the item reappears there. If removed items shared blocks with clones or hard links, the status bar offers "Rescan for exact sizes".
- [x] Failures (no permission, already gone) are reported per item; the rest still move.
- **Result:** 42 tests.
  - Ancestor totals after trashing match a fresh scan exactly.
  - Protected paths are blocked.
  - Partial failure is handled.
  - Tests use a fake Trash, plus one real Trash round trip that puts its file back.
  - I broke the size updates and the `/usr` block on purpose, and the tests caught both.

### Session 3.2: Undo + inspection ✅ (2026-11-21)
- [x] **⌘Z undo / ⇧⌘Z redo** through the window's Edit menu ("Undo Move to Trash"). Puts items back at their original paths and back in the tree with their totals.
  - Never overwrites: if something new is at the original spot, or the Trash was emptied, it says so and leaves things alone.
  - A new scan clears old undo steps.
- [x] **Quick Look** on spacebar (and in the right-click menu). **Open** with ⌘↓, or Open in Finder for folders.
- [x] **Multi-select:** ⇧/⌘-click in the list, ⌘-click in the treemap (all selected blocks outlined).
  - The status bar shows "N selected · X on disk · frees ~Y", with items inside a selected folder counted once.
  - Right-click and ⌘⌫ act on the whole selection.
- **Found along the way:** macOS only treats a step as Redo if it's registered *during* the undo. The first version registered it after the background restore finished, which would have silently broken ⇧⌘Z. Fixed by registering every step up front. The undo/redo test aborts if that's reverted.
- **Result:** 50 tests, including a full ⌘Z → ⇧⌘Z → ⌘Z cycle through a real `UndoManager`, restoring out of a Trash inside the scan, refusing to overwrite, and an emptied Trash.
- 🧭 **Decided (2026-11-21): Trash only.** MacDirStat never deletes anything permanently: no "Delete Immediately", not even behind a setting. Emptying the Trash stays a Finder action.

---

## Phase 4: Change over time

**Goal:** answer "where did my space go since last week?", the thing no existing tool does well.

### Session 4.1: Save scans ✅ (2026-11-21)
- [x] Every finished scan is saved to **SQLite** at `~/Library/Application Support/MacDirStat/history.sqlite`.
  - Kept: folders ≥ 1 MB, every folder in the top 2 levels, and files ≥ 50 MB.
  - Paths are stored once and shared by all snapshots, in their familiar form (`/Users/…`).
  - The tree is copied on the main thread and written in the background, so a Move to Trash mid-save can't corrupt it.
- [x] **History panel** under the list: past scans of the current folder, newest first, with the change between each (red = grew, green = shrank). Right-click to delete a snapshot. A **Save each scan** switch turns saving off.
- [x] CLI: `--scan <folder> --save [--db file]` and `--history [folder] [--db file]`.
- **Result** (whole disk, 1.2M items):
  - Each snapshot keeps **29k items**. The first takes **10.2 MB**, each repeat **+0.9 MB** (target: under 20 MB).
  - Saving takes 0.17 s; loading takes **0.014 s** (target: under 1 s).
  - 58 tests: what's kept, shared paths, per-folder history, delete (incl. orphaned paths), reopening, and model save/list with saving on and off.

### Session 4.2: Diff view ✅ (2026-11-21)
- [x] **Compare** the current scan with any saved snapshot (⇄ button or right-click in History, or "What changed since the last scan?"), or two snapshots with each other.
- [x] **Changes tab** in the sidebar.
  - Lists only the **top-most place each change happened**: a chain of folders that grew because of one subfolder collapses to that subfolder, and a new folder is listed once, not with everything inside it.
  - Rows expand to their breakdown and show before → after with **NEW / GONE** badges. Click to find the item in the tree.
  - Follows the On Disk / Reclaimable / File Size switch.
- [x] **Growth** color mode for the treemap (toolbar switch, on automatically when comparing): red grew, blue shrank, orange new, gray unchanged.
  - Blocks without data borrow their color from the nearest changed folder, scaled to that folder's size, so a small change in a huge folder stays gray.
- [x] Live comparisons read items that dropped under the 1 MB snapshot threshold from the tree, so they count as "shrank", not "gone".
- [x] CLI: `--compare <folder> [--png out.png] [--save]` compares a fresh scan with the folder's newest snapshot.
- **Found along the way:**
  - The first list was a wall of rows (476 for one benchmark run), so I redesigned it as top-most places with expandable breakdowns: **20 rows**.
  - Whole-disk scans mix `/System/Volumes/Data` with `/Users/…` paths. That broke nested-row hiding and would have left the whole-disk Growth treemap gray. Fixed, and covered by a test.
  - The first Growth render tinted everything red, because it borrowed the root's change. Fixed.
- **Real result** (whole disk, about an hour apart): **+4.89 GB** is one row, `model-bench/results/MiniMax-M2.7…/20261121-101927`. It expands to two new benchmark tests, each a 2.44 GB clone of the game.
- 67 tests: diff rules, top-most and chain collapsing, whole-disk paths, measure choice, real before/after files (new / gone / shrank), snapshot-to-snapshot.

### Session 4.3: Lenses ✅ (2026-11-21)
- [x] **Color** switch in the toolbar: **Type · Age · Last Used** (plus **Growth** while comparing).
  - Age = last modified. Last Used = last read or written by anything.
  - Folders take the newest time inside them, ignoring their own access time: listing a folder, as every scan does, updates it.
  - One-hue blue ramp (steps 600 → 100): old items are the lightest and stand out.
  - Checked against the data-viz rules: 2.15:1 to 13.15:1 contrast against the background, ΔE ≈ 10 between steps. Legend and hover text name every bucket.
- [x] **Big & Untouched** tab: items over a size (100 MB to 5 GB) unused for a period (3 to 24 months).
  - Lists the *top-most* stale items (an old project is one row) and dims everything else in the treemap. Multi-select and Move to Trash work from the list.
  - Never suggests what the Trash rules would refuse, but still looks inside protected folders like `~/Library`.
- [x] **Apps and packages are judged whole.**
  - For apps, "used" means **opened** (from Spotlight): macOS reads files inside apps all the time.
  - A never-opened app counts from its newest real file. Bundle-folder and symlink dates change when an app is copied into place, not when it's updated.
- [x] CLI: `--untouched <folder> [--min bytes] [--months n]`, `--render … --color age|lastUsed`.
- **Found along the way:**
  - Scans must not change access times. Verified (and tested) for both scanners.
  - A folder's own access time is useless, because listing it updates it.
  - The first version listed *pieces* of iMovie, then suggested macOS system assets, then missed iMovie because of its symlinks' dates. All fixed and tested.
  - The data-viz guidance caught my first, rainbow color scale.
- **Real result** (whole disk): the only things 500 MB+ and unused for 6+ months are **iMovie (3.91 GB)** and **GarageBand (1.09 GB)**, both never opened. Your home folder is only a month old, so nothing in it qualifies yet.
- 76 tests.

---

## Phase 5: Know what you're looking at

**Goal:** turn "what is this 40 GB folder?" into a plain answer.

### Session 5.1: Known-paths knowledge base ✅ (2026-11-21)
- [x] **Built-in guide** of 49 well-known space users, each with a name, a safety level, an explanation, and the *proper* way to clear it (with a Terminal command to copy, where one exists).
  - Safety levels: ✅ safe to delete · ⚠️ safe but slow to get back · ⛔ don't delete here.
  - Covers Xcode (DerivedData, module cache, Archives, DeviceSupport, previews), simulators and runtimes, app caches, Homebrew/npm/pip/uv/pnpm/Cargo/Gradle caches, `node_modules`, `.venv`, `.git`, Hugging Face/Ollama/LM Studio models, Photos, Mail, Messages, iOS backups, iCloud Drive, Docker, Steam, aerial wallpapers, swap, and apps.
  - Stored as Swift data, not JSON: a resource file is fragile in the hand-built `.app`, and Swift data is checked by the compiler and tests.
- [x] Patterns support `~`, `*`, globs (`*.photoslibrary`) and `**`; the most specific match wins (exact names beat globs). Items inside a known folder say so ("Inside: Xcode build data").
- [x] **Info inspector** (⌘I or toolbar): sizes, dates (apps: when last opened), and the guide's card with safety badge, explanation, how to clear, and a Copy button for the command. MacDirStat never runs commands itself.
- [x] **Shared space** card in the inspector: for an APFS clone or hard link, the other copies/names in the scan (click to select), how many are outside it, and what deleting just this vs all of them frees. Edited clones and folders explain why On Disk and Reclaimable differ. **Reclaimable** is now the default size.
- [x] **Cushion shading** (toolbar toggle, ⌥⌘C, on by default): per-pixel cushion treemap (van Wijk & van de Wetering) like WinDirStat, rendered off the main thread. `--render --flat` draws the old look.
- [x] **Safety badges** on known items in the list (status colors, always with icon + label/tooltip).
- [x] **Trash sheet:** "don't delete here" and "slow to get back" add warnings you must acknowledge; safe items get a green note.
- [x] CLI: `--known <folder> [--min bytes]`.
- **Real result (home folder):** 21 known items ≥ 50 MB, led by **iOS DeviceSupport 7.29 GB (safe)**, simulator devices 4.2 GB, two game repos' git histories at 3.6 GB each, iCloud Drive 2.6 GB, and app caches 1.9 GB.
- **Found along the way:** the "most specific wins" test passed only because of list order; now it's order-independent, and a test fails if globs ever outrank exact names. Added an Xcode module-cache entry after the real scan mislabeled it.
- 85 tests.

### Session 5.2: Developer junk finder
- [ ] One view that finds `node_modules`, `.venv`/`venv`, `target/`, `build/`, `dist/`, `.next/`, `DerivedData`, `.gradle`, `Pods` and `__pycache__` across a root (default `~/Documents/repos`).
- [ ] Columns: project, kind, size, **last time the project was touched** (based on its git activity or source files). Sort by "big and stale".
- [ ] Clean selected (Trash, using Phase 3).

### Session 5.3: Duplicates + Ask Claude (optional)
- [ ] **Duplicate finder:** group by size, then hash the first and last 64 KB, then do a full hash. Clones are flagged as *not* wasted.
- [ ] **Ask Claude** (optional): right-click → "What is this?" sends **only the path, size and file names in the folder** (never contents) to the Claude API, using your own API key from Keychain.
- 🧭 **You decide:** include Ask Claude at all? Which model / how much to spend per question?

---

## Phase 6: Speed & polish

### Session 6.1: Real cushion shading
- [ ] Van Wijk **cushion treemaps** (the actual WinDirStat look): the lighting is computed for every pixel on the GPU with a Metal shader (SwiftUI `.layerEffect` or an `MTKView`).
- **Done when:** a 100k-tile treemap redraws at 60 fps while the window resizes.

### Session 6.2: Memory + live updates
- [ ] Compact tree storage (contiguous arrays instead of one object per file), targeting under 150 bytes per file. A 5M-file disk then fits in about 750 MB.
- [ ] **FSEvents:** watch the scanned folder and rescan only the folders that changed, live.

### Session 6.3: Find things
- [ ] **Search / filter** box: name contains, extension, size above N, modified before date. Matches highlight in the treemap.
- [ ] Click a legend entry to highlight all files of that type, plus an **extension table** (type, total size, count).
- [ ] Export to CSV/JSON.

### Session 6.4: Settings
- [ ] Settings window: exclusion list, size units (decimal/binary), color palette, minimum tile size, history retention.

---

## Phase 7: Always-on

### Session 7.1: Menu bar mini-mode
- [ ] Menu bar item: a free-space ring and the top 5 growers since the last scan. Click to open the main window.
- [ ] Optional **launch at login** (`SMAppService`).

### Session 7.2: Alerts
- [ ] Notify when free space drops below a threshold, or a folder grows more than N GB in a day ("`DerivedData` grew 12 GB today").
- [ ] Light background re-scan on a schedule, low priority, only while plugged in.
- 🧭 **You decide:** thresholds, and how chatty the notifications should be.

---

## Phase 8: Share it (optional)

### Session 8.1: Make it real
- [x] ~~Final name~~: **MacDirStat** (2026-11-21). Before sharing publicly, check Apple's guidelines on using "Mac" in app names.
- [ ] 🧭 App icon.
- [ ] Apple Developer ID ($99/yr), **signing + notarization** in `build-app.sh`, a DMG.
- [ ] Sparkle for auto-updates.

### Session 8.2: Open it up
- [ ] License (MIT?), screenshots, and a public README.
- [ ] Make the GitHub repo public, with a release built by GitHub Actions.
- 🧭 **You decide:** free and open source, or a paid build?

---

## Next up

**You:** select things in the app and open the Info inspector (⌘I). Check that the guide reads right, especially for `iOS DeviceSupport` and your caches.

**Then Phase 5, Session 5.2: developer junk finder** (`node_modules`, `.venv`, `build/`, `DerivedData`… across your repos, with when each project was last touched). Still on branch `phase-5-knowledge`.
