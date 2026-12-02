# photos-cleanup

A native macOS app (SwiftUI) for reviewing and clearing unwanted photos in the
Photos library. It deletes only photos the user accepted as Remove, only when the user
clicks Apply to Photos…, after macOS confirms; Photos keeps them in Recently Deleted for
30 days. Kept photos go to one album, "Photos Cleanup - Keep".

## One Swift package

All code is one SwiftPM package (`Package.swift`) with no dependencies. There is no
server, no web UI, no Node and no Python. Every Photos library access goes through
PhotoKit in `PhotosCleanupCore`. No osxphotos, no Full Disk Access.

`../../photo-cleanup` is a separate project: the command-line tool this app's
library code was taken from. The app no longer tracks it. Do NOT import it,
depend on it, point any build/config at it, or copy changes in from it.
Keep this sibling-repo note out of code and config comments — it belongs only here.

## Layout

- `Sources/PhotosCleanupCore/` — no UI framework. `Library.swift`: PhotoKit and Vision behind the `PhotoLibrary` protocol. `Verdicts.swift`: Foundation Models behind `Judge`. `Passes.swift`: pass names, tooltips, thresholds, candidate filter, time grouping. `Cleanup.swift`: the `Cleanup` actor (photo list, Vision job, verdict queue, commits, caches). `Export.swift`: the `Exporter` actor and `ExportManifest` behind Export. `Import.swift`: the `Importer` actor and `ImportScan` (matching, the move plan) behind Import. `Demo.swift`: `DemoLibrary` and `DemoJudge`, the fixture-driven `PhotoLibrary` and `Judge` behind demo mode, and `demoFixtures`. `Review.swift`: `ReviewModel`, the screen's state and every label it shows
- `Sources/PhotosCleanupApp/` — the SwiftUI app: views only, no decisions. `Thumbnails.swift`: `PHCachingImageManager` with settings measured in the grid spike (`feea7cb`; removed, see git history). `Info.plist` holds the release version; `PhotosCleanup.entitlements` the App Sandbox and the Photos entitlement the hardened runtime requires (folders come from pickers, kept as bookmarks in `Bookmarks.swift`); `AppIcon.svg` the icon. `ExportView.swift`: the Export screen. `ImportView.swift`: the Import screen. `OverviewView.swift`: the Overview, where the app opens
- `Sources/photos-import/` — `swift run photos-import <dir> [--dry-run]`: the app's Import from a terminal, a thin wrapper over `Importer` (`Import.swift`). Sorts a folder into `<dir>/Already in Photos/` (in the library, or a copy of a file that is) and `<dir>/Not in Photos/` (to drag into Photos), paths mirrored; `<dir>/Check date/`, beside `Not in Photos/` so importing `Not in Photos/` never takes them, holds files with no camera date, which Photos would date by file creation. A rerun moves what `Not in Photos/` and `Check date/` now have in the library to `Already in Photos/`, and what `Already in Photos/` has that the library lacks back to `Not in Photos/` — unless the manifest recorded it as imported: a photo since merged or deleted in Photos moves to `<dir>/Removed/` and stays there. `Already in Photos/manifest.tsv` records the library photo each `Already in Photos/` file stands for; a file with a row isn't matched again while that photo is in the library, so reruns never swap files between `Already in Photos/` and `Not in Photos/`. In library: same pixel size and capture time (`LibraryIndex` in `Import.swift`); a time-zone offset counts only with the same file name or the same 16×16 thumbnail. Delete Me photos count as not in the library. Older `Done/` and `Import/` folders (their old names) are moved to the new ones, with the manifest. Writes `photos-import.tsv` in `$TMPDIR`. `--skip <subdir>` (CLI only): a library export, never moved, whose photos (and their copies elsewhere) are never new. Never writes to the library. Photos access goes to the terminal
- `scripts/app.sh` — builds, bundles and signs `.build/Photos Cleanup.app`; `run` opens it; `smoke` opens it and exits 0 once the library loads. A bare binary from a shell never gets its window in front. `demo` builds "Photos Cleanup Demo" (`com.khivi.photos-cleanup.demo`) with fixtures and opens it with `--demo`
- `scripts/demo/` — demo mode's fixtures: `manifest.json` (photos, Vision results, albums, verdicts) and `generate.swift`, which draws the images at build time
- `Tests/` — Core tests with a fake `PhotoLibrary` and `Judge`, so they run without a library or Apple Intelligence
- Public docs: `README.md`, `CONTRIBUTING.md` (dev and release), `SECURITY.md`, `ARCHITECTURE.md`

## Naming a pass

A pass has exactly one name, set in `Passes.all` in `Sources/PhotosCleanupCore/Passes.swift`: the key (`bursts`) is the
view and the `decisions.jsonl` kind; the title (`Bursts`) is the tab label. No synonyms: not
"clusters" for Bursts. `everyPassHasOneName` (Swift Core tests) enforces this, including the
app's tab labels (`ReviewModel.tabs`).

Album names don't come from pass titles: every pass keeps into `Passes.keepAlbum`. Only
`Passes.waitingAlbum` reads `<Title> - Delete Me`, the albums older versions filed Remove
photos into, so renaming a pass strands its old Delete Me album.
`decisions.jsonl` keeps old keys (`utility` is now `paperwork`).

## Dev

```bash
scripts/app.sh run     # build, sign ad hoc, open; log in .build/photos-cleanup-app.log
swift test             # Core tests
```
