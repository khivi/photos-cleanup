# TODO

Done items live in `git log`. This file keeps open work and decisions that still constrain it.

## Stack — DECIDED 2026-10-29: native SwiftUI app

The app is a Swift package with no dependencies: `PhotosCleanupCore` plus the SwiftUI app, bundled and signed by `scripts/app.sh`.
All library access goes through PhotoKit, in-process. Vision and Foundation Models also run in-process.
See [ARCHITECTURE.md](ARCHITECTURE.md).

- **Build:** SwiftPM, plus a script that assembles and signs the `.app` bundle. No Xcode project.
- **Thumbnails:** the app owns a `PHCachingImageManager` (`.highQualityFormat`, caching ~30 rows ahead).
- **Distribution:** Homebrew ships a cask, not a formula; the Mac App Store ships a sandboxed build of the same app. The app asks for its own Photos permission.

Not pursuing:

- **Threshold settings.** The constants in `Passes` are set by eye on the real library; add a setting only when a pass's picks are wrong in practice. Similar shares Bursts' `similarMaxDistance` (0.45): split it only when Similar shows groups that aren't repeats.
- **GB figures, or a sort by file size.** No file sizes are read: `PHAssetResource`'s `fileSize` is an undocumented key. Decided 2026-12-03: no size proxy either. The Videos pass already sorts longest first; a Long videos pass would put each video in two passes, and pixel size isn't file size because codec and bitrate vary.
- **Apply to Photos in the Apply dialog, not a tab.** The tab is a grid: select accepted photos and Send back to review before anything is deleted. A dialog can't hold that.
- **Quick Wins queue and confidence labels.** Decided 2026-12-03: no pass has a reliable "how sure" signal. Verdicts are yes/no, so Screenshots and Paperwork would all get one label. A cross-pass queue would rebuild the Review screen.
- **Places ("from one trip").** Decided 2026-12-03: place names need reverse geocoding, a network call; the app promises none (README, SECURITY.md) and has no network entitlement.
- **Recent photos ("Added this week").** Decided 2026-12-03: the Overview already counts what is left in each pass, and Keeps leave the passes for the Keep album, so after one full cleanup those counts are the new photos. PhotoKit has no public date-added.
- **Eyes open.** Decided 2026-12-03: until a ★ with closed eyes shows up on the real library. Vision gives eye landmarks, not openness, so it needs a threshold set by eye, a new request, a cache change and a rescan. It would rank the ★, not only explain it.
- **Streaks, widgets, reminders, swiping, video compression, Live Photo → still.** Phone retention features; compression and conversion re-import through PhotoKit and lose metadata.

## Packaging and CI

Homebrew is the install path: the cask in `khivi/homebrew-photos-cleanup` installs the signed, notarized app zip from each GitHub Release. Release steps are in [CONTRIBUTING.md](CONTRIBUTING.md#release).

`ci.yml` lints every push on ubuntu. The macOS jobs run only on master, since the pre-push hook builds, tests and smoke-tests on a Mac: `swift build` and `swift test` on `macos-latest` (no macOS 27 SDK: the no-verdicts fallback) and `xcode-27` (verdicts compiled in), where it also builds and signs the `.app`. A green master then calls `release.yml`.

## Visibility

Say on every page: macOS 15 or later; Screenshots and Paperwork verdicts need macOS 27 with Apple Intelligence.

- [ ] **Landing page:** one GitHub Pages page (headline, screenshots or a GIF, Download button to the latest release, requirements), set as the repo homepage.
- [ ] **Listings:** posts on r/macapps and r/apple; Show HN (lead with the on-device Vision and Foundation Models work); pull requests to `serhii-londar/open-source-mac-os-apps` and `jaywcjlove/awesome-mac`; AlternativeTo and MacUpdate; Product Hunt once the landing page is up. Claude drafts; the user posts.
- [ ] **Official Homebrew cask** (`brew install --cask photos-cleanup` without the tap). Homebrew turns down repos that aren't yet well known, about 75 stars.

## Mac App Store

0.11.0 (build 274) was released on 2026-11-29. 0.12.0 (build 313), submitted the same day, was Ready for Distribution by 2026-12-01. 0.12.1, the first build the `store` job uploaded, was submitted on 2026-12-02 and released on 2026-12-03. App ID 6833111040; `AppStore.provisionprofile` expires 2027-11-10.

- [ ] Check the store install of 0.12.1: Photos access, Import and Export folders kept across relaunch, no Show in Photos.

## UX

Decided 2026-11-16: "Low Quality" keeps its name. It names what the pass scores (blurry, dark or accidental), and fits the one-word tabs. "Candidate" stays in code and developer docs: a photo a pass may suggest, never shown in the UI. Apply keeps "Apply" (it deletes and files Keeps). Decided 2026-12-02: the tab of accepted photos is "Apply to Photos"; its button reads "Apply to Photos…", the same name, with no count; the dialog gives the count. Decided 2026-12-03: "Apply N Accepted…" was tried and dropped, because it didn't match the tab, and the count on the button read as the open pass's.

- [ ] **Toolbar drawn twice on an empty tab.** On macOS 27, every toolbar button showed twice for seconds on an empty tab, already before `5d70536` regrouped the toolbar. Not the cause: adding or removing items, the Info panel's animation, `ContentUnavailableView`. Worked around 2026-12-04 by showing no toolbar buttons on an empty tab. Find the cause if it shows up on a tab with photos.

Out of scope: search, filtering, browsing, album management, metadata views. Photos does those.

## photos-import

Decided: import stays through Photos (drag or File → Import, for its duplicate detection); the tool stays read-only on the library, and moves files only within the folder.
