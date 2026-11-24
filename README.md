# MacDirStat

A native macOS disk-usage treemap, in the spirit of WinDirStat. Personal project. See [ROADMAP.md](ROADMAP.md) for the phases and [PLAN.md](PLAN.md) for design notes.

## Run it

```bash
./build-app.sh --open
```

That builds `build/MacDirStat.app` (release, ad-hoc signed) and launches it. For a quick debug run without bundling: `swift run`.

To install it like a normal app:

```bash
./build-app.sh --install
```

That copies it to `/Applications/MacDirStat.app` and puts a `MacDirStat` shortcut on the Desktop. Run it again after changes to update the installed copy. Full Disk Access is granted per copy, so grant it to the `/Applications` one.

The icon is `Resources/AppIcon.png`, drawn by `swift scripts/make-icon.swift Resources/AppIcon.png`; the build turns it into `AppIcon.icns`.

### Command-line checks

The same binary has two headless modes, useful for checking numbers without the UI:

```bash
build/MacDirStat.app/Contents/MacOS/MacDirStat --scan ~/Documents          # totals + largest items; compare with `du -sk`
build/MacDirStat.app/Contents/MacOS/MacDirStat --scan ~/Documents --engine posix   # same, using the simple reference scanner
build/MacDirStat.app/Contents/MacOS/MacDirStat --bench ~/Documents         # time both scanners, check they agree
build/MacDirStat.app/Contents/MacOS/MacDirStat --disk ~/Documents --png bar.png   # disk bar numbers (+ image)
build/MacDirStat.app/Contents/MacOS/MacDirStat --scan ~/Documents --save     # scan and save a snapshot
build/MacDirStat.app/Contents/MacOS/MacDirStat --history ~/Documents        # list saved snapshots
build/MacDirStat.app/Contents/MacOS/MacDirStat --compare ~/Documents --png growth.png   # what changed since the last snapshot
build/MacDirStat.app/Contents/MacOS/MacDirStat --untouched ~ --months 6     # big items unused for 6+ months
build/MacDirStat.app/Contents/MacOS/MacDirStat --known ~                    # what the built-in guide recognizes
build/MacDirStat.app/Contents/MacOS/MacDirStat --render ~/Documents out.png [--measure onDisk] [--flat] # draws the treemap to a PNG (cushions unless --flat)
```

### Tests

```bash
swift test                                                         # fixture-based tests (~10 s)
MACDIRSTAT_COMPARE="/Applications:~/Library" swift test --filter Real   # also compare both scanners on real folders
```

## Using the app

- **Scan Macintosh HD** (the big button, or the Scan Folder menu) for the whole startup disk. The **disk bar** at the top always shows the whole disk: your scan, the rest, macOS, system volumes and free space.
- **Full Disk Access:** without it, macOS hides some folders (Mail, Messages, app data). The orange banner links to the setting. Since the build is ad-hoc signed, the grant likely needs redoing after each rebuild.
- **Pick a folder:** the **Scan Folder** toolbar menu (quick locations, recent folders, Choose Folder…), ⌘O, or drag a folder onto the window.
- **Left (list):** everything in the current folder, largest first. Click the chevrons to expand. Double-click a folder to zoom into it.
- **Right (treemap):** each block is a file, sized by space on disk and colored by type. Hover to identify, click to select (the list jumps to it), double-click to zoom in one level.
- **Breadcrumb / ⌘↑:** go back up.
- **Right-click** anything: Reveal in Finder, Copy Path, Zoom In, Scan This Folder Only.
- **Cushions** (toolbar, ⌥⌘C): WinDirStat-style shading. Each block is lit like a pillow and folders show as bigger bumps. On by default.
- **Size by** (toolbar): Reclaimable (the default: what deleting would actually free, with APFS clones and hard links counted once), On Disk (like Finder's Get Info and `du`, which count every clone in full), or File Size. Striped blocks share their space with clones.
- **Status bar:** totals, unreadable folders (click for the list and a Full Disk Access shortcut), hard links, iCloud-only files.

- **Move to Trash…** (right-click, or ⌘⌫ on the selection): a confirmation sheet lists what goes, warns about risky spots (`~/Library`, iCloud Drive, git repos, apps, recent changes), refuses system and standard folders, and shows how much emptying the Trash would actually free. Nothing is ever deleted permanently; MacDirStat only moves things to the Trash.
- **⌘Z** puts trashed items back (⇧⌘Z moves them again). **Spacebar** opens Quick Look; **⌘↓** opens the file.
- **History:** every scan is saved (folders ≥ 1 MB, files ≥ 50 MB) to `~/Library/Application Support/MacDirStat/history.sqlite`. The History panel under the list shows past scans of the folder and how much it changed. Turn saving off with the switch there.
- **What changed?** In the History panel, click "What changed since the last scan?" (or ⇄ on any snapshot). The **Changes** tab lists where things grew or shrank, and the treemap switches to **Growth** colors (red grew, blue shrank, orange new).
- **Color** (toolbar): Type, **Age** (last modified) or **Last Used** (last read or written). Old items are the lightest blue.
- **Big & Untouched** tab: large items nothing has used in months, as one row per stale folder or app. Apps count from when you last *opened* them. Select and Move to Trash from there.
- **Info** (⌘I): details for the selected item and, for about 50 well-known space users (Xcode, caches, simulators, `node_modules`, models, Photos…), what it is, whether it's safe to delete, and the proper way to clean it up. Known items get a ✅ / ⚠️ / ⛔ badge in the list. Clones and hard links get a **Shared space** card listing the other copies and what deleting one or all of them frees.
- **Multi-select:** ⇧/⌘-click in the list, ⌘-click in the treemap. The status bar totals the selection.

## Code map

| File | What it does |
|---|---|
| `Scanner/DirectoryScanner.swift` | The fast scanner: `getattrlistbulk` (batches of entries with attributes per system call) on a pool of worker threads. Size on disk = allocated bytes, rounded up to 512 like `du`. Symlinks not followed, other volumes and automounts skipped, iCloud placeholders flagged. |
| `Scanner/POSIXScanner.swift` | The simple single-threaded `readdir` + `fstatat` scanner from Phase 1, kept as the reference the fast one is tested against. |
| `Scanner/ScanTypes.swift` | Stats, progress, errors. |
| `Scanner/SharingTracker.swift` | Hard links and APFS clones: counts hard links once (alphabetically-first path), works out **reclaimable** size, reads clone attributes, and handles the compressed-file, resource-fork and read-only-volume quirks. |
| `Disk/DiskLayout.swift` | Reads APFS container/volume usage (`diskutil apfs list`), purgeable space and snapshots; splits the disk into bar slices that always sum to capacity. |
| `Disk/Firmlinks.swift` | Maps Data-volume paths to familiar ones (`/System/Volumes/Data/Users` → `/Users`), and the Full Disk Access check. |
| `Views/DiskBarView.swift` | The disk bar and the Full Disk Access banner. |
| `Cleanup/DeletionPolicy.swift` | What may be moved to the Trash (blocked areas, warnings). |
| `Cleanup/CleanupPlan.swift` | Turns a selection into a plan for the confirmation sheet; `TreeEditor` updates the tree's totals after a move. |
| `Cleanup/Trasher.swift` | Moves items to the real Trash (or a fake one in tests) and reports results. |
| `Views/CleanupSheet.swift` | The Move to Trash confirmation sheet. |
| `History/Database.swift` | Minimal SQLite wrapper. |
| `History/HistoryStore.swift` | Saves and loads scan snapshots (which items are kept, shared path table). |
| `History/SnapshotDiff.swift` | Compares two snapshots: changes, the top-most places they happened, and matching to the tree for Growth colors. |
| `Views/ChangesView.swift` | The Changes tab and Growth colors. |
| `Treemap/Lenses.swift` | Age / Last Used color scale, the Big & Untouched finder (apps by Spotlight's last-opened date), and how tiles are colored and dimmed. |
| `Views/UntouchedView.swift` | The Big & Untouched tab. |
| `Knowledge/KnowledgeBase.swift` | The built-in guide: known paths, safety levels, how to clear them; path pattern matching. |
| `Views/InspectorView.swift` | The Info inspector, the guide's card, the shared-space card, and list badges. |
| `Treemap/Cushions.swift` | WinDirStat-style cushion shading, rendered per pixel off the main thread. |
| `Model/SharingSummary.swift` | What a file shares with clones or hard links, and what deleting frees. |
| `Views/HistoryPanel.swift` | The History panel under the list. |
| `Tests/MacDirStatTests/` | Fixture builder (every tricky file type) and tests, including the opt-in real-folder comparison. |
| `Model/FileNode.swift` | One file/folder in the tree. Children sorted largest first. |
| `Model/FileCategory.swift` | Extension → category → color. |
| `Treemap/TreemapLayout.swift` | Squarified treemap layout, hit testing. Items too small to see get lumped into one "many small items" block. |
| `Treemap/TreemapView.swift` | Draws tiles with SwiftUI `Canvas`; hover/selection overlay; legend. |
| `App/AppModel.swift` | App state: scanning, zoom, selection, expanded rows, recents. |
| `Views/` | Main window, sidebar list, toolbar menu, status bar. |
| `App/CLI.swift` | `--scan` and `--render` modes. |

## Phase 1 verification (2026-11-21, macOS 27.2, Apple Silicon)

| Folder | MacDirStat | `du -sk` | Files | Scan time |
|---|---|---|---|---|
| `~/Documents/repos` | 159,231,236 KiB | 159,231,236 KiB | 291,951 | 4.0 s |
| `/Applications` | 15,607,828 KiB | 15,607,828 KiB | 364,030 | 5.6 s |
| `~/Library/Caches` | 1,126,436 KiB | 1,126,436 KiB | 5,173 | 0.2 s |

Exact matches. Treemap layout for `repos`: ~30k tiles in 8 ms.

## Known limits (for later phases)

- APFS clones are counted at full size for each copy (same as `du`), so a folder of cloned files looks bigger than the space it really uses.
- Snapshots and purgeable space aren't shown. Scanning `/` would double-count firmlinked system folders.
- Shading is a simple gradient, not true WinDirStat cushions.
- Scanning runs on one thread. `getattrlistbulk` plus running several folders at once should be several times faster.
