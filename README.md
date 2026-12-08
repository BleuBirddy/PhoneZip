<img src="PhoneZip/Assets.xcassets/AppIcon.appiconset/AppIcon.png" alt="PhoneZip icon" width="120">

# PhoneZip

An iPhone app that copies your photos, videos and documents onto a USB
drive, checks every file, and then (if you say so) deletes the originals
from the phone. It goes in parts of up to 500 items or 4 GB, each zipped, unzipped
onto the drive and checked, so a library far bigger than the phone's free
space (say 3,000 videos, 100 GB) still goes out in one run.

## Why it exists

The goal is a full copy of the phone on a NAS. iOS has no built-in way to
export the whole photo library plus documents as plain files, and copying
thousands of photos one by one is slow and easy to get wrong. PhoneZip turns
everything into a single file, which is easy to move to a USB drive and from
there to the NAS.

Nothing is uploaded anywhere. The app has no account, no network code and no
tracking; the zip stays on the phone until you move it.

## Screenshots

From the iPhone 18 Pro simulator: choosing what to export, adding a folder
from Files, the export running, and the finished zip.

<p>
  <img src="docs/screenshots/1-ready.png" alt="Main screen with photos, videos and a School folder selected" width="200">
  <img src="docs/screenshots/2-pick-folder.png" alt="Files picker open on On My iPhone" width="200">
  <img src="docs/screenshots/3-exporting.png" alt="Export in progress, 9 of 10 items, zipping laptop-backup.dmg" width="200">
  <img src="docs/screenshots/4-done.png" alt="Finished export of 413.1 MB with Share or Save button" width="200">
</p>

## What goes in the zip

```
iPhone Export 2026-10-30 20.17 - Photos, Videos & Documents.zip
├── Photo Library/
│   ├── Photos/2024/2024-05/IMG_0001.HEIC
│   ├── Photos/2024/2024-05/IMG_0001.MOV      ← the Live Photo video, same name
│   ├── Photos/2024/2024-06/IMG_0042.JPG      ← an edited photo, as it looks in Photos
│   ├── Photos/2024/2024-06/IMG_0042 (original).HEIC   ← and its untouched original
│   ├── Videos/2024/2024-07/IMG_0050.MOV
│   ├── Screenshots/2024/2024-07/IMG_0051.PNG
│   ├── Screen Recordings/...
│   └── Photos/Undated/...
├── Documents/                         ← each picked folder, by where it is
│   ├── On My iPhone/Downloads/...     ← subfolders kept
│   └── iCloud Drive/Taxes/...
└── Skipped files.txt                  ← only if something couldn't be read
```

- **Photos and videos:** the whole library, oldest first, filed by kind
  (photos, videos, screenshots, screen recordings) and the month they were
  taken. The export's name says what it holds. Edited photos and videos are exported as you see them in
  Photos, plus their untouched original (`… (original).HEIC`), so nothing is
  lost if the phone's copy is deleted later. Live Photos include their video,
  RAW+JPEG pairs include the RAW, and hidden photos and every frame of a
  burst are included. Each exported file is dated when the photo was taken,
  not when it was exported. Photos kept
  only in iCloud ("Optimize iPhone Storage") are never downloaded without
  asking: once everything on the phone is exported, PhoneZip asks whether to
  download them or leave them out (listed in `Skipped files.txt`). Shared
  Albums are never included.
- **Documents:** iOS never lets an app read every file on the phone. Instead
  you pick folders in the Files picker (On My iPhone, iCloud Drive, ...) and
  everything inside them goes in. App folders under On My iPhone (the ones with
  an app icon) are separate locations and have to be picked one by one.
- **Skipped files:** anything that couldn't be read (an iCloud download that
  failed, say) is listed in `Skipped files.txt` (inside the zip, or in the
  export folder on the drive), so missing files don't go unnoticed. A skipped
  file never stops the rest: everything else is still copied, checked and
  can be deleted.

## Save Space (lower quality)

Photos and videos are already compressed, so zipping them (or using RAR or
7-Zip) saves only 1–5%. To make an export much smaller, turn on **Save
Space** under Size. It re-encodes instead of zipping harder:

- **Photos** become HEIC at quality 0.6, full resolution, with date, location
  and camera details kept. About 60% smaller than the simulator's JPEGs.
- **Videos** (Live Photo videos included) become 1080p HEVC, about 7 Mbps.
  A 4K 50 Mbps clip shrank by 87%. **Keep Original-Quality Videos** leaves
  them exactly as they are.
- A file that fails to re-encode, or wouldn't get smaller, goes in untouched.
- Documents from folders are never changed.

This is lossy, and starting such an export first shows a warning that spells
out what is lost. Anything that was shrunk is never offered for deletion, so
the full-quality original always stays on the phone.

## Using it

1. Open PhoneZip and tap **Allow Photo Access**, then **Allow Full Access**.
   With "Limited Access" only the photos you selected are exported.
2. Turn Photos / Videos on or off, and tap **Add Folder…** for any documents.
3. Plug in your USB drive, tap **Choose Drive…** and choose the drive (or a
   folder on it) under Locations. PhoneZip remembers it, so next time the
   button reads **Copy to *drive name*** as soon as it's plugged in.
4. Tap **Copy to *drive name***. Keep the app open, and the phone and drive
   plugged in; the screen stays on while it works. PhoneZip goes in parts:
   - it zips up to 500 items or 4 GB, whichever comes first (a photo with
     its Live Photo video or original counts once), or fewer when the phone
     gets low on space,
   - unzips that part into one folder on the drive
     (`iPhone Export 2026-10-30 20.17/`), reads every file back to check it,
   - removes the part's zip from the phone, and starts the next part.

   **Cancel** stops after the file it's on. Parts already copied stay on the
   drive and their originals can still be deleted.
5. You see what was copied and checked. Tap **Delete Originals from
   iPhone…** to free up the phone, or **Keep Them**. PhoneZip shows exactly
   what will be deleted and asks first; iOS then asks again before deleting
   photos.

You can also skip the drive: **Create Zip Only** builds one zip of
everything and leaves it in **Files › On My iPhone › PhoneZip** (and under
Saved Zips, with a Share button) to move another way. Swiping a saved zip
away asks first, since it is deleted for good and may be the only copy.
**Move to Drive…** on the finished zip unzips and checks it the same way.

One zip needs free space for the whole export. When there isn't enough,
PhoneZip says so before starting and offers to **Make It in Batches**: each
zip fills the free space, then PhoneZip waits while you share or save it
somewhere else and delete it from the phone, and makes the next one. Because
those zips leave the phone, batches never offer to delete originals. If iOS
closes the app, the main screen offers **Continue Batches**, which zips what
isn't in a finished part yet.

### What deleting does

- Only originals whose copy on the drive was read back and matched are
  deleted. A photo is deleted only if *all* its files (edit, original, Live
  Photo video, RAW) were exported and matched, so an export that stopped
  partway never deletes a photo it only half copied. Anything that failed
  stays on the phone, along with the zip; that zip never counts as the copy,
  since it is on the same phone. A copy that failed its check is
  removed from the drive, so it can't pass for a backup.
- A photo, video or document changed after it was copied (edited, cropped,
  even favorited) is kept, since its copy is no longer current. So are
  photos synced from a computer, which iOS doesn't let apps delete. Both are
  reported.
- Photos go to **Photos › Recently Deleted** for 30 days. The space comes back
  only after that's emptied, and until then they can be recovered.
- Documents go to Files' **Recently Deleted** where the location has one.
- **If iCloud Photos is on, deleting from the phone also deletes from iCloud
  and every other device.** The same goes for files picked from iCloud Drive.
- Albums, favorites, captions and people tags aren't part of the copy.
- A folder on the phone itself can't be chosen as the "drive": deleting the
  originals after copying to the same phone would leave no copy anywhere else.

### The USB drive

- Format the drive as **exFAT**. FAT32 can't hold files over 4 GB. Most NAS
  USB ports read exFAT (on Synology it may need enabling in Package Center),
  so the drive can then go straight into the NAS.
- It needs free space for everything in the export. PhoneZip checks before
  each part and stops without deleting anything if the drive is too small;
  what was copied before that can still be deleted.
- Thumb drives and portable SSDs run on the phone's power; an older spinning
  hard drive may need a powered hub.
- Speed depends on the phone: USB-C Pro models copy at USB 3 speed with a
  USB 3 cable; other iPhones manage roughly 30–40 MB/s. Every file is also
  read back to check it, so expect roughly twice the plain copy time.

### Limits

- **Free space:** each part is built on the phone, so a part stops early
  when less than 500 MB would be left. A single photo or video needs free
  space of about twice its size (the downloaded copy and its place in the
  zip); one that is bigger than that is skipped, listed in
  `Skipped files.txt`, and stays on the phone.
- **Stay in the app:** iOS pauses apps that leave the screen, which pauses the
  export and the copy to the drive.
- **The finished step doesn't survive closing the app:** Delete Originals is
  offered right after the copy. If PhoneZip is closed in between, the copy
  stays on the drive, but deleting originals needs a new export.
- **Deleted photos don't free space right away:** they sit in Recently
  Deleted, so deleting doesn't make room for the parts of the same run. The
  parts never need that room anyway, since each part's zip is removed once
  it's on the drive.
- **File names the drive can't store:** exFAT and FAT drives (and Windows)
  refuse names with `\ : * ? " < > |` or ones ending in a dot or space. In the
  export those characters become `_`; the file on the phone keeps its name.
- **Not encrypted:** the zip and the drive copy are full, readable copies of
  your photos and files. Keep the drive somewhere safe.

## How it works

The export runs in the background, one item at a time
([`Exporter.swift`](PhoneZip/Exporter.swift)):

1. **List everything first.** [`PhotoSource`](PhoneZip/PhotoSource.swift) asks
   PhotoKit for every photo and video and picks which stored files of each to
   export (edited version or original, plus the Live Photo video).
   [`FolderSource`](PhoneZip/FolderSource.swift) walks each picked folder,
   skipping hidden files and PhoneZip's own folder (otherwise an export could
   end up zipping itself). [`ZipPathAllocator`](PhoneZip/ExportItem.swift)
   gives every file a unique path in the zip, so two `IMG_0001.HEIC` from the
   same month become `IMG_0001.HEIC` and `IMG_0001 (2).HEIC`.
2. **Add files one by one.** Each photo or document is first copied to a
   temporary file (documents through a file coordinator, which makes iCloud
   Drive download files that are only placeholders, including hidden
   `.Name.icloud` stand-ins), then added to the zip, and the temporary file
   deleted. Extra space never goes beyond the zip plus one item. Working from
   a finished local copy matters: ZIPFoundation leaves the zip's index
   damaged if reading fails halfway through an entry, which used to make the
   whole zip unreadable on the drive, so nothing could be checked or deleted.
3. **Write the zip with [ZIPFoundation](https://github.com/weichsel/ZIPFoundation).**
   Photos and videos are *stored* (already compressed, so compressing them again
   costs minutes and saves almost nothing); documents are *deflated*. The zip
   uses ZIP64 when needed, so archives over 4 GB open on Mac, Windows and NAS.
   File names are normalized so accented names (like "Café") show correctly on
   Windows.
4. **Check space before every file.** The exact size is known once the
   temporary copy exists; if the zip can't take it with 500 MB to spare, the
   part ends there and the copy carries over to the next part. On failure or
   cancel the half-written zip is deleted. A new export never overwrites an earlier one: two exports
   in the same minute become `… 20.17.zip` and `… 20.17 (2).zip`. While
   building, it records where every file in the zip came from (which photo,
   which document); only that record decides what can be deleted later.
5. **Copy to the drive** ([`DriveTransfer.swift`](PhoneZip/DriveTransfer.swift)).
   Entries are unzipped straight from the phone onto the drive (no copy of the
   zip on the drive, which would need double the space). Each file is flushed
   to the drive, then read back with the cache bypassed and compared with the
   CRC-32 checksum and size stored in the zip. Entry paths that would escape
   the export folder are refused. Every part goes into the same export
   folder (paths are unique across parts). If a part's copy is cancelled or
   the drive fills up, only what that part added is removed.
6. **Delete originals.** Photos are deleted through PhotoKit, which shows its
   own confirmation and moves them to Recently Deleted. Documents are moved to
   Files' Recently Deleted, or deleted through a file coordinator where there
   is none, so iCloud Drive stays in step.

The drive is remembered with a bookmark of the folder you picked. iOS gives
apps no list of attached drives; the Files picker is the only way in, and the
bookmark keeps that permission for next time.

## Building and running

Requirements: a Mac with Xcode (built with Xcode 27) and
[XcodeGen](https://github.com/yonaskolb/XcodeGen) (`brew install xcodegen`).
The app targets iOS 17 and later.

The Xcode project isn't in git; it is generated from `project.yml`:

```bash
cd ~/Developer/PhoneZip
```

```bash
xcodegen generate
```

```bash
open PhoneZip.xcodeproj
```

Then in Xcode pick your iPhone (or a simulator) at the top and press Run (⌘R).
Signing uses the development team set in `project.yml`; change
`DEVELOPMENT_TEAM` there (and run `xcodegen generate` again) to sign with a
different account. The first time, the iPhone may ask you to trust the
developer under **Settings › General › VPN & Device Management**, and needs
Developer Mode on.

Run `xcodegen generate` again after adding, moving or deleting source files.

Unit tests ([`PhoneZipTests`](PhoneZipTests/PhoneZipTests.swift)) cover what
decides whether an original may be deleted, and failures that are hard to
produce by hand (a damaged zip, a bad copy on the drive). Run them with
⌘U in Xcode.

Debug builds take two launch arguments for testing parts with a small
library: `-PZBatchSize 4` makes parts of 4 items, and `-PZFreeLimit 70000000`
makes the phone look like it has 70 MB to spare (minus the zips PhoneZip
holds). Set them in Xcode under Product › Scheme › Edit Scheme › Arguments,
or pass them to `xcrun simctl launch`.

Build from the command line for the simulator (the output lands in
`DerivedData/Build/Products/Debug-iphonesimulator/PhoneZip.app`, which git
ignores):

```bash
xcodebuild -project PhoneZip.xcodeproj -scheme PhoneZip -destination 'platform=iOS Simulator,name=iPhone 18 Pro' -derivedDataPath DerivedData build
```

### App icon

The icon is drawn in code by [`Tools/make-icon.swift`](Tools/make-icon.swift).
To change it, edit the colors or shapes there and redraw it from the repo root:

```bash
swift Tools/make-icon.swift
```

If the phone keeps showing the old icon after a reinstall, delete the app and
run it again (this deletes zips still stored inside PhoneZip, so move them off
first).

## Project layout

| Path | What it does |
| --- | --- |
| `PhoneZip/ContentView.swift` | The single screen: photo access, folder list, progress, finished zip, saved zips |
| `PhoneZip/Exporter.swift` | Runs each step: the export in parts, the copy to the drive, the clean-up |
| `PhoneZip/DriveTransfer.swift` | Unzips onto the drive, checks every file, deletes checked originals |
| `PhoneZip/PhotoSource.swift` | Reads the photo library through PhotoKit |
| `PhoneZip/FolderSource.swift` | Reads folders picked in Files |
| `PhoneZip/ExportItem.swift` | One item to export, and unique paths inside the zip |
| `Tools/make-icon.swift` | Draws the app icon |
| `docs/screenshots/` | Simulator screenshots used in this README |
| `PhoneZip/PrivacyInfo.xcprivacy` | Privacy manifest the App Store requires (no tracking, no data collected) |
| `PhoneZipTests/PhoneZipTests.swift` | Unit tests for the delete rules, drive copy checks and Save Space |
| `project.yml` | XcodeGen project definition (settings, signing, ZIPFoundation version) |
