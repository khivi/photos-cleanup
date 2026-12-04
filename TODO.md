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

- **Edited copies.** Photos keeps edits inside the same photo; Photos' own Duplicates album finds exported copies saved back.
- **HEIC savings estimate.** Photos and iCloud already store new photos as HEIC.
- **Threshold settings.** The constants in `Passes` are set by eye on the real library; add a setting only when a pass's picks are wrong in practice. Similar shares Bursts' `similarMaxDistance` (0.45): split it only when Similar shows groups that aren't repeats.
- **Dry run.** Nothing changes until Apply is confirmed.
- **Date range.** The Keep album hides reviewed photos, so a rerun shows only new ones.
- **Side-by-side compare in a group.** ←/→ in the preview flips between frames.
- **Anything sorted by size, or "you can recover N GB".** No file sizes are read: `PHAssetResource`'s `fileSize` is an undocumented key.
- **Show Only Remove.** Removed 2026-12-02: switching the grid to its empty state crashed 0.12.1 in AppKit's constraint update. Each section header counts its Keeps and Removes instead.
- **Apply to Photos in the Apply dialog, not a tab.** The tab is a grid: select accepted photos and Send back to review before anything is deleted. A dialog can't hold that.
- **Quick Wins queue and confidence labels.** Decided 2026-12-03: no pass has a reliable "how sure" signal. Verdicts are yes/no, so Screenshots and Paperwork would all get one label. A cross-pass queue would rebuild the Review screen.
- **Short sessions (a ~30-photo queue).** Decided 2026-12-03: you can stop after any section and Apply. Accepted photos are saved across a quit; marks that are not accepted are not, so quitting with marks asks first (#37).
- **Progress stats (photos removed and kept to date).** Decided 2026-12-03: motivation only, like streaks. Totals would also undercount: logs before the release after 0.12.1 held only photos with a verdict.
- **Places ("from one trip").** Decided 2026-12-03: place names need reverse geocoding, a network call; the app promises none (README, SECURITY.md) and has no network entitlement.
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

0.11.0 (build 274) was released on 2026-11-29. 0.12.0 (build 313), submitted the same day, was Ready for Distribution by 2026-12-01. 0.12.1, the first build the `store` job uploaded, was submitted on 2026-12-02. App ID 6833111040; `AppStore.provisionprofile` expires 2027-11-10.

- [ ] Check the store install of 0.12.1 once Apple approves it: Photos access, Import and Export folders kept across relaunch, no Show in Photos.

## UX

Decided 2026-11-16: "Low Quality" keeps its name. It names what the pass scores (blurry, dark or accidental), and fits the one-word tabs. "Candidate" stays in code and developer docs: a photo a pass may suggest, never shown in the UI. Apply keeps "Apply" (it deletes and files Keeps); Decided 2026-12-02: the tab of accepted photos is "Apply to Photos"; its button reads "Apply to Photos…", the same name, with no count; the dialog gives the count. Decided 2026-12-03: "Apply N Accepted…" was tried and dropped, because it didn't match the tab, and the count on the button read as the open pass's.

Proposed 2026-11-16 (product review): make cleanup a routine, not a one-off. Not built yet.

- [ ] **Recent photos:** "Added this week: 249 photos, 18 screenshots, 6 blurry". PhotoKit has no public date-added, so this needs creation date or a seen-before list the app keeps.
- [ ] **Richer "Why this photo?":** reasons as a checklist, for Remove marks too, not only the ★. `ReviewModel.why` already writes the losing case ("Face quality 0.41 (best in the group 0.72)"); drop its ★-only guard, add edited, screenshot and "in no album" from `Photo`, and a Low Quality line against `Passes.lowQualityMax`. Eyes open is the next item.
- [ ] **Eyes open in "Why this photo?":** "eyes closed" as why a burst frame lost. Not measured today: face quality (`VisionResult.face`) is general and covers only the worst face. Needs a face-landmarks Vision request in `Library.swift`, cached, and a rescan.
- [ ] **Insights:** name a Screenshots or Paperwork section by its story ("24 screenshots of directions or receipts"): one text-only Foundation Models call per section, over the verdicts' `reason`s. Bursts, Similar and Low Quality have no description to build from; one would cost an image call per photo.

Out of scope: search, filtering, browsing, album management, metadata views. Photos does those.

## photos-import

Decided: import stays through Photos (drag or File → Import, for its duplicate detection); the tool stays read-only on the library, and moves files only within the folder.
