# App Review information

## Fields

- Sign-in required: No. The app has no accounts.
- Contact first name, last name, phone, email: fill in yourself.
- Attachment: none needed.
- Notes: paste the text in the block below.

## Notes

```text
Photos Cleanup helps clear unwanted photos from the Photos library. It suggests screenshots, bursts, similar shots, blurry shots and short videos to delete, and files the user's decisions into albums. It never deletes on its own.

PERMISSION
The app needs Photos access with Full Access (read and write). Please choose Allow Full Access at the first prompt. If access is denied or limited, the app shows "No access to Photos" with an Open Privacy Settings button, and nothing else works. The app has no network code and sends no data anywhere.

TRY IT (about two minutes)
1. The app opens on Overview, which counts the photos each pass has to review. In the sidebar under Cleanup, pick Screenshots, Bursts, Videos or Low Quality. Wait for the progress bar to finish. A pass shows one section at a time (a month, quarter or year, or a group of shots), with its place in the header, for example "Burst 1 of 12".
2. Photos marked Remove are dimmed with a gray "Remove" tag; the rest are Keep. In Bursts and Similar the best shot is shown large and tagged "★ Best shot". Select a photo and press the Delete key to switch it between Keep and Remove.
3. Click Accept (or press Return). Skip leaves the section for later. An accepted section leaves the pass, moves to "Apply to Photos", and the next section opens. Nothing has changed in Photos at this point, and Undo (toolbar, Cmd-Z) reverses it.
4. Open "Apply to Photos" in the sidebar to see what was accepted. Click "Apply to Photos…". The dialog lists how many photos will be deleted per pass, and warns if they are not in an export. Click Apply. macOS shows its own confirmation dialog. The photos marked Remove are deleted only if the user confirms there; Photos keeps them in Recently Deleted for 30 days. The rest go into the album "Photos Cleanup - Keep", which the Photos app shows. To avoid deleting anything during review, cancel the macOS dialog: nothing changes.

The app deletes only photos the user accepted as Remove, and only through that macOS dialog. It never changes or deletes anything else. Favorites are never suggested, and by default neither are photos in the user's own albums.

WHAT A SMALL LIBRARY SHOWS
A pass is empty when the library has nothing for it. Most likely to have content in any library:
- Screenshots: lists every screenshot.
- Videos: lists every video, longest first (clips under 2 seconds start as delete).
- Bursts: two or more shots within a minute of each other. Similar: shots of the same scene on the same day.
- Low Quality: blurry or dark shots; often empty.
- Unsure lists the photos accepted as Unsure (?) in a pass; it starts empty.
Importing a few screenshots and a few quick back-to-back photos into Photos is enough to fill Screenshots and Bursts.

macOS 27 AND APPLE INTELLIGENCE
Screenshots and Paperwork use Apple's on-device Foundation Models, which need macOS 27 or later with Apple Intelligence on. Without it, Screenshots still lists the screenshots but every one starts as Keep (the user can mark them by hand), Paperwork stays empty, and a note under the grid says why. Everything else (Bursts, Similar, Low Quality, Videos, Export, Import) works on macOS 15 or later using Vision, with no Apple Intelligence.

EXPORT AND IMPORT (File menu: Export… and Find New Photos…)
Export copies photos and videos to a folder the user picks. Import sorts a folder the user picks into Already in Photos and Not in Photos subfolders on disk, then the user imports in Photos. Both touch only folders chosen in the macOS open panel, and never delete anything or change the Photos library.
```
