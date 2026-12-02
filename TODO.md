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

0.11.0 (build 274) was released on 2026-11-29. 0.12.0 (build 313), submitted the same day, was Ready for Distribution by 2026-12-01. App ID 6833111040; `AppStore.provisionprofile` expires 2027-11-10.

- [ ] Check the store install of 0.12.0: Photos access, Import and Export folders kept across relaunch, no Show in Photos.
- [ ] Turn on the `store` job in `release.yml`. It signs from `MACOS_CERT_P12`, so merge only after step 3:
  1. In App Store Connect, Users and Access, Integrations: check that the role of key `NOTARY_KEY_ID` may upload builds (App Manager or Developer). Otherwise make a new key and replace the three `NOTARY_*` secrets.
  2. In Keychain Access, select "Developer ID Application", "Apple Distribution" and "3rd Party Mac Developer Installer" (all Amit Khivesara) and export them together as one `release.p12`.
  3. Replace both in fnox profile `release`, then in GitHub:
     `base64 -i release.p12 | ~/.claude/skills/fnox/fnox-set.sh MACOS_CERT_P12 release`,
     `~/.claude/skills/fnox/fnox-set.sh MACOS_CERT_PASSWORD release` (the export password),
     then from this repo `fnox exec -P release -- sh -c 'printf %s "$MACOS_CERT_P12" | gh secret set MACOS_CERT_P12 && printf %s "$MACOS_CERT_PASSWORD" | gh secret set MACOS_CERT_PASSWORD'` (stdin, so the values stay out of `ps`). Then `trash release.p12`.
  4. Bump `CFBundleShortVersionString` in the same PR, since `release.yml` skips a released version. After merge, watch the `store` job; if only it fails, use "Re-run failed jobs".
  5. In App Store Connect, add the uploaded build to a new version and submit it for review.

## UX

Decided 2026-11-16: "Low Quality" keeps its name. It names what the pass scores (blurry, dark or accidental), and fits the one-word tabs. "Candidate" stays in code and developer docs: a photo a pass may suggest, never shown in the UI. Apply to Photos… keeps "Apply" (it deletes and files Keeps); Delete in Photos… keeps "delete" (it only deletes).

- [ ] **Import screenshot**, when a page needs one: from a sample folder with a neutral path (the demo's is under `.build/`).
- [ ] **Delete in Photos… re-checks Delete Me albums.** `Cleanup.delete` uses album membership from launch, so a photo moved out of a Delete Me album in Photos since then is still deleted (it is in the list and the macOS prompt). Needs a `PhotoLibrary` method that fetches the current members of the waiting albums, plus its fake.

Proposed 2026-11-16 (product review): make cleanup a routine, not a one-off. Not built yet.

- [ ] **Quick Wins / Review Needed:** one queue of obvious removals across passes (junk screenshots, burst extras), then the harder ones. Needs a confidence signal: verdicts are yes/no today, Vision scores and burst distance are the only gradients.
- [ ] **Confidence labels:** "Recommended Remove" vs "Needs Review" on a section, from the same signal as Quick Wins.
- [ ] **Short sessions:** a queue of ~30 photos with an estimated time, instead of a whole pass. A daily queue is fine; streaks and reminders stay out (see Not pursuing).
- [ ] **Recent photos:** "Added this week: 249 photos, 18 screenshots, 6 blurry". PhotoKit has no public date-added, so this needs creation date or a seen-before list the app keeps.
- [ ] **Progress stats:** photos removed and kept to date, from `decisions.jsonl`. Counts only: no GB (see Not pursuing).
- [ ] **Richer "Why this photo?":** reasons as a checklist (eyes open, largest face, screenshot, not in an album, not edited), for Remove marks too, not only the ★.
- [ ] **Insights:** name a section by its story ("17 near-identical photos from one trip", "24 screenshots of directions or receipts") with Foundation Models.

- [ ] **Sidebar holds only cleanup queues:** move Export and Import out of Transfer into the File menu (Export…, Import Folder…). Keep the Apply dialog's not-exported warning and a way to Export from it. Later, weigh folding Not in Photos Yet into the Apply dialog.

Out of scope: search, filtering, browsing, album management, metadata views. Photos does those.

## photos-import

Decided: import stays through Photos (drag or File → Import, for its duplicate detection); the tool stays read-only on the library, and moves files only within the folder.
