---
name: app-store
description: "Release checklist for a new version: What's New, review notes, screenshots, App Store Connect, store check. TRIGGER when the user asks what to do for a release or App Store submission."
allowed-tools: Bash, Read, Edit, Write, Skill
---

# app-store

The build pipeline is `CONTRIBUTING.md` → Release. This skill adds the steps around it that live in App Store Connect and in `docs/app-store/`. Ask for the version number if the user hasn't given it.

Claude never submits in App Store Connect, never bumps `Info.plist` on `master` unasked, and never runs `gh release edit` before the user approves the notes.

## Before the version bump

1. **What's New** in `docs/app-store/listing.md`: a `## What's New in <version> (4000 max, N used)` section above the previous one. Write it from `git log --no-merges v<last>..origin/master`, for users: what changed for them, not how. N is the character count of the text in the block. No ★: App Store Connect rejects it.
2. **Review notes** in `docs/app-store/review-notes.md`: check every step and label against the app. Removed views, renamed buttons and moved menus are what go stale.
3. **Listing fields** in `listing.md`: Description and Promotional Text still true; no price words in Subtitle, Promotional Text or Keywords (guideline 2.3.7).
4. **Screenshots**, if the UI changed: retake from the demo (`scripts/app.sh demo`), driving it with cmux-cua and capturing with `screencapture -l <window id> -o -x`. Sizes: `docs/app-store/screenshots/0N-*.jpg` 2880×1800, `docs/screenshot.jpg` 1600×1000, `docs/social-preview.png` 1280×640. Window active, so the traffic lights are colored. Build from the commit being released, not an older checkout.
5. **Sandbox check**: `/run-app sandbox check`.
6. Merge all of it to `master` first.

## Release (user)

1. Bump `CFBundleShortVersionString` in `Sources/PhotosCleanupApp/Info.plist` on `master`. Green CI calls `release.yml`. Watch it with `/monitor-github-actions`; if only the `store` upload fails, use "Re-run failed jobs".

## After `release.yml` finishes

1. **GitHub notes**: draft them in the format of the previous release (`gh release view v<last>`): the What's New as bullets, then `## Upgrade` with Homebrew, Download and Mac App Store lines. After the user approves, run `gh release edit v<version> --notes-file <file>`.
2. **App Store Connect (user)**: add the version, paste What's New, upload screenshots if they changed, paste the review notes, select the uploaded build, submit for review.
3. Update `listing.md`'s "Listing fields as submitted for" line and `TODO.md` → Mac App Store with the submit date and build.

## After Apple approves (user)

1. Install from the store and check: Photos access, Import and Export folders kept across a relaunch, no Show in Photos. Record the release date in `TODO.md` and tick the check.
