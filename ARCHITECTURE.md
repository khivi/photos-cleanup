# Architecture

Photos Cleanup is a native macOS app, written in Swift and SwiftUI.
It reads the Photos library, suggests photos to clear, and files your choices into albums.
Everything runs on your Mac. The app deletes only photos you accepted as Remove, only when you click Apply to Photos…, and only after macOS asks you to confirm. Otherwise it only adds photos to one album, "Photos Cleanup - Keep".

## Overview

```mermaid
flowchart LR
    subgraph app["Photos Cleanup.app · one Swift process"]
        ui["PhotosCleanupApp<br/>SwiftUI views, thumbnails"]
        model["ReviewModel<br/>tabs, choices, labels"]
        core["Cleanup actor, passes,<br/>PhotoKit, Vision,<br/>Foundation Models"]
    end
    photos[("Photos library")]
    cache[("Caches/<br/>photos-cleanup")]

    ui --> model
    model --> core
    ui -- "thumbnails<br/>(PHCachingImageManager)" --> photos
    core -- "read, add to albums" --> photos
    core -- "Vision results,<br/>verdicts" --> cache
```

## Modules

The Swift package has no dependencies.

| Target | Role |
| --- | --- |
| `PhotosCleanupCore` | No UI framework. The library access, the passes, the background jobs and the screen's model. The tests drive it with fakes. |
| `PhotosCleanupApp` | The SwiftUI app. Views only: every decision and label comes from `ReviewModel`. |

`PhotosCleanupCore` has these files:

| File | Role |
| --- | --- |
| `Library.swift` | The `PhotoLibrary` protocol and `PhotoKitLibrary`. It authorizes, lists photos, looks up assets, runs Vision (feature print, `isUtility`, aesthetics score, face capture quality) and adds photos to albums. |
| `Verdicts.swift` | The `Judge` protocol and `FoundationModelsJudge`. It returns kind, keep/delete and a short summary for one photo. It needs macOS 27 and Apple Intelligence. |
| `Passes.swift` | `Passes.all` (one key and title per pass), the tooltips, the thresholds, the candidate filter, time grouping and the similarity split. |
| `Cleanup.swift` | The `Cleanup` actor. It holds the photo list, the Vision job, the verdict queue, commits and the caches. |
| `Export.swift` | The `Exporter` actor and `ExportManifest`. Export copies originals, edits and Live Photo videos to `<destination>/YYYY/MM`. `.photos-export.tsv` there records what each run wrote, so the next run copies only new or changed photos. It never deletes from the destination. |
| `Import.swift` | The `Importer` actor and `ImportScan`. Import checks a folder of old photos against the library by pixel size and capture time, and plans moves into `Already in Photos/` (in the library, or a copy; older versions' `Done/` moves there) and `Not in Photos/` (to import in Photos; older versions' `Import/` moves there). It never writes to the library. |
| `Review.swift` | `ReviewModel` (`@Observable`, main actor). The sidebar and its counts, keep/delete marks with undo, the selection, the preview, what Accept sends, Apply and Delete in Photos…, progress, the In Delete Me Albums list (photos older versions left in Delete Me albums; the tab shows only while there are any), and every label the window shows. |

`PhotosCleanupApp` has these files:

| File | Role |
| --- | --- |
| `PhotosCleanupApp.swift` | The app, its window and the Settings window. It calls Core's `launch(...)` with PhotoKit and the saved settings, then shows the review screen. |
| `ReviewScreen.swift` | The sidebar, the toolbar, the grid, the Info panel (an `.inspector`, ⌘I) and the menu commands. A pass shows one section (`ReviewModel.currentGroup`) at a time, with "Burst 12 of 847" (`focusPosition`), Skip and Accept in the header. Start Cleanup and Continue (`advance`) start a cleanup run, shown as a strip with the step and one bar for the run (`runLabel`, `runProgress`); choosing a view ends it. Bursts and Similar show the ★ as a hero that fills the window, the other shots in a grid below; the other passes show the section's grid, by month, quarter or year (`Period`, Settings, Sections; the header's menu, `sectionChoice`, sets the open pass's own until quit). All, Apply to Photos and In Delete Me Albums scroll every section; All has an Accept per section. Each photo in Bursts and Similar has a ☆ on hover that picks it as the ★ (`pickBest`), and the toolbar has Undo. The keys (Return, K, 1–9, ⌘Z) are shortcuts for these buttons. The grid takes the arrow keys, Space, Return and 1–9; K, ⌫ and the other shortcuts are menu items. It refreshes the model every 2 s while work runs. |
| `Thumbnails.swift` | One `PHCachingImageManager`: high-quality thumbnails, cached about 30 rows ahead of the visible ones, and the large preview. The settings come from the grid spike (`feea7cb`). |
| `ExportView.swift` | The Export screen: destination, counts, progress and failures. |
| `ImportView.swift` | The Import screen: the checked folders, their counts, and Import…, which sorts the folder, then a note on importing `Not in Photos/` in Photos, with Open in Photos. |
| `SettingsView.swift` | The Settings window: Sections (applied at once), and Albums that keep photos safe: All my albums except a list (`albums_ignore`), or Only these albums (`albums_safe`, with Photos Cleanup - Keep always on it). |

The tests fake `PhotoLibrary` and `Judge`, so they need no library and no Apple Intelligence. Launch is in Core too: `launch(...)` authorizes, loads, starts Vision and builds the `ReviewModel`. The app only supplies PhotoKit, the judge and the saved settings.

## The passes

`Passes.all` gives each pass one key and one title.
The key names the view and the pass in `decisions.jsonl`. The title is the tab label.
Every pass keeps into one album, `Passes.keepAlbum` ("Photos Cleanup - Keep"). `<Title> - Delete Me` albums are only read: older versions filed Remove photos there.

| Pass | Candidates | Signal | Default |
| --- | --- | --- | --- |
| Screenshots | Screenshots | Foundation Models verdict | The verdict |
| Paperwork | Non-screenshot photos that Vision marks `isUtility` | Foundation Models verdict | The verdict. A "screenshot" verdict is always keep. |
| Bursts | Photos taken within 60 s of each other | Vision feature-print distance below 0.45. `isUtility` images never group. | Best shot: keep. Others: delete. An edited shot is the best, and every edited shot is keep. Then, in a group with faces, the best worst face (`VNDetectFaceCaptureQualityRequest`, to 0.1). Then the highest aesthetics score. |
| Similar | Photos of one calendar day, not in a Bursts group | Feature-print distance below 0.45 to the group's first photo. `isUtility` images never group. | As Bursts. |
| Low Quality | All other candidates | Vision aesthetics score at or below −0.75 | Delete. Edited photos: keep. |
| Videos | Videos | Duration, longest first. No Vision, no verdicts. | Under 2 s: delete. Others: keep. |

Every pass skips favorites, photos in your own albums, and photos already in its own albums.
The other passes skip videos.

## Data flow

```mermaid
sequenceDiagram
    participant V as SwiftUI views
    participant M as ReviewModel
    participant C as Cleanup actor
    participant L as PhotoKitLibrary
    participant P as Photos library

    Note over C,L: Launch
    C->>L: authorize, photos
    L->>P: read photos and albums
    C-)L: vision, in batches of 20 (background)
    L--)C: print, isUtility, score → disk cache

    Note over V,L: Open a pass
    V->>M: select(pass)
    M->>C: pass(key)
    C-)L: judge (1024 px image, background)
    L--)C: kind, keep/delete, summary → disk cache
    V->>M: refresh() every 2 s while work runs

    Note over V,P: Apply
    V->>M: apply()
    M->>C: apply(delete, keep)
    C->>L: delete (macOS confirms), then add to "Photos Cleanup - Keep"
    L->>P: one change each
```

1. **Launch.** The app asks for Photos access. `Cleanup.load()` reads the photo list once.
2. **Vision analysis.** A background job sends all still photos to `PhotoKitLibrary.vision` in batches of 20. Results go to a disk cache. Bursts, Similar, Low Quality and Paperwork read this cache.
3. **Verdicts.** When you open Screenshots or Paperwork, the classifier queues the photos with no verdict. It renders each as a 1024 px image and asks Foundation Models. Verdicts go to a disk cache. A photo the model refuses is cached and never queued again. Any other failure is retried at the next launch.
4. **Thumbnails and preview.** The views ask `PHCachingImageManager` directly. Nothing is written to disk. The preview shows the local copy first. If the full photo is only in iCloud, Photos downloads it.
5. **Accept, then Apply.** A section's Accept moves the section's Keep and Remove photos to Apply to Photos, and its Unsure photos to Unsure (`ReviewModel.unsure`, saved in `unsure`; also held). Apply to Photos is `ReviewModel.pending`, saved in `pending`, and held out of every pass by `Cleanup.hold`. Nothing is written to Photos, so ⌘Z restores the app's state alone. Apply to Photos… shows what it deletes per pass, and how many of those the export lacks. `Cleanup.apply` then deletes every Remove photo in one `PhotoLibrary.delete`, behind one macOS confirmation. If you cancel, nothing changes and everything stays pending. Otherwise it adds the Keeps to "Photos Cleanup - Keep" and logs each photo it deleted or kept in `decisions.jsonl`. Delete in Photos… logs its deletes there too. Apply is not undoable; Photos keeps deleted photos in Recently Deleted for 30 days. Accepting in Unsure sends each photo on with the pass it came from. A pending photo saved under `all`, from the removed All view, still applies.
6. **Delete in Photos.** Only for Delete Me albums older versions left. In In Delete Me Albums, `Cleanup.delete` keeps only photos in a Delete Me album and calls `PhotoLibrary.delete`. macOS shows its own confirmation. If you cancel, PhotoKit reports a user cancel, the library returns 0 and nothing changes. Otherwise the photos leave the model's lists. Photos keeps them in Recently Deleted for 30 days.

Blocking PhotoKit and Vision calls run off the actor, so the screen never waits behind a batch.

## Caches

The app is sandboxed, so its files live in `~/Library/Containers/com.khivi.photos-cleanup/Data/Library`. All caches are in `Caches/photos-cleanup/` there. Delete the folder to reset them.

| File | Contents | Reset when |
| --- | --- | --- |
| `vision-38db2b8a.jsonl` | Feature print, `isUtility`, score and face quality per photo. A row without a face quality is analysed again when its photo is in a Bursts or Similar group | You change `Cleanup.visionCache` |
| `verdicts-66bf2472.jsonl` | Foundation Models verdict per photo, and the photos it refused | You change `Cleanup.verdictCache` |

The cache names are fixed constants in `Cleanup.swift`. Earlier versions derived the hashes from helper sources, and the constants keep those values so old caches still load.
The app does not detect a change in the Vision requests or the verdict prompt.
After such a change, rename the constant to force a recompute. Old files stay in the folder.

`Application Support/photos-cleanup/albums_ignore` lists albums whose membership doesn't protect a photo.

`Application Support/photos-cleanup/decisions.jsonl` has one line per photo deleted or kept: uuid, decision, time, and the pass when there was one. It is not in Caches because macOS may purge Caches and the log is the only record of what was removed. A log from an older version, in `Caches/photos-cleanup/`, is moved there at launch. Rows from the Screenshots and Paperwork passes also carry the verdict the pass showed (`verdict_kind`, `verdict_keep`), to measure the model's accuracy.

`pending` in the same folder lists accepted photos not yet applied, as `bursts<TAB>uuid<TAB>keep`. `unsure` lists photos accepted as Unsure, as `bursts<TAB>uuid`; a photo no longer in the library drops out at launch.

## Security

- The app has its own Photos access. It needs no Full Disk Access.
- The release is signed with Developer ID, uses the hardened runtime and is notarized. The hardened runtime denies Photos access without the `com.apple.security.personal-information.photos-library` entitlement, and the App Sandbox limits file access to folders you pick (kept as security-scoped bookmarks) and the app's own container.
- The app makes no network calls and opens no port. When you preview a photo that is stored only in iCloud, Photos downloads it.

## Tools

| Area | Tools |
| --- | --- |
| Swift | SwiftPM, Swift 6 from the Xcode Command Line Tools, SwiftUI, swift-testing (`swift test`) |
| Bundle | `scripts/app.sh`: builds, assembles and signs the `.app` |
| Checks | pre-commit: linters, a Swift package build, gitleaks, markdownlint, codespell |
| Release | GitHub Actions on the `xcode-27` runner, notarization, and a Homebrew cask |

## Decisions

| Decision | Reason |
| --- | --- |
| Native SwiftUI app (0.4.0, 2026-10-29) | The grid spike showed PhotoKit thumbnails scroll smoothly for the whole library. One app replaces a server, a React UI and the Node toolchain, and gets its own Photos permission instead of the terminal's. |
| SwiftPM and a script, no Xcode project | The package already built everything. `scripts/app.sh` adds the bundle, the icon and the signature. |
| `ReviewModel` in Core, views hold no logic | The screen's rules are tested with the fakes, without a window. Core imports Observation, not SwiftUI. |
| Swift instead of Python | Vision, PhotoKit and Foundation Models are Swift APIs. One process needs no helper processes or JSON protocol. |
| PhotoKit, not osxphotos | PhotoKit is Apple's supported API. It needs Photos access instead of Full Disk Access, and it writes albums directly. |
| Vision aesthetics score for Low Quality | Apple's private score rated documents lowest. Vision rates accidental shots lowest, which is what the pass is for. |
| One background Vision pass for three passes | Each photo is analysed once. The cache makes later launches instant. |
