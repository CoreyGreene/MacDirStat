# Winderstat

A native macOS disk-usage treemap, in the spirit of WinDirStat. Personal project. See [ROADMAP.md](ROADMAP.md) for the phases and [PLAN.md](PLAN.md) for design notes.

## Run it

```bash
./build-app.sh --open
```

That builds `build/Winderstat.app` (release, ad-hoc signed) and launches it. For a quick debug run without bundling: `swift run`.

### Command-line checks

The same binary has two headless modes, useful for checking numbers without the UI:

```bash
build/Winderstat.app/Contents/MacOS/Winderstat --scan ~/Documents          # totals + largest items; compare with `du -sk`
build/Winderstat.app/Contents/MacOS/Winderstat --render ~/Documents out.png # draws the treemap to a PNG
```

## Using the app

- **Pick a folder:** the **Scan Folder** toolbar menu (quick locations, recent folders, Choose Folder…), ⌘O, or drag a folder onto the window.
- **Left (list):** everything in the current folder, largest first. Click the chevrons to expand. Double-click a folder to zoom into it.
- **Right (treemap):** each block is a file, sized by space on disk and colored by type. Hover to identify, click to select (the list jumps to it), double-click to zoom in one level.
- **Breadcrumb / ⌘↑:** go back up.
- **Right-click** anything: Reveal in Finder, Copy Path, Zoom In, Scan This Folder Only.
- **Status bar:** totals, unreadable folders (click for the list and a Full Disk Access shortcut), hard links, iCloud-only files.

Nothing is ever deleted. Phase 1 is read-only.

## Code map

| File | What it does |
|---|---|
| `Scanner/DirectoryScanner.swift` | Walks folders with `opendir`/`readdir`/`fstatat` on a background thread. Size on disk = `st_blocks × 512`. Hard links counted once, symlinks not followed, other volumes skipped, iCloud placeholders flagged. |
| `Model/FileNode.swift` | One file/folder in the tree. Children sorted largest first. |
| `Model/FileCategory.swift` | Extension → category → color. |
| `Treemap/TreemapLayout.swift` | Squarified treemap layout, hit testing. Items too small to see get lumped into one "many small items" block. |
| `Treemap/TreemapView.swift` | Draws tiles with SwiftUI `Canvas`; hover/selection overlay; legend. |
| `App/AppModel.swift` | App state: scanning, zoom, selection, expanded rows, recents. |
| `Views/` | Main window, sidebar list, toolbar menu, status bar. |
| `App/CLI.swift` | `--scan` and `--render` modes. |

## Phase 1 verification (2026-11-21, macOS 27.2, Apple Silicon)

| Folder | Winderstat | `du -sk` | Files | Scan time |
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
