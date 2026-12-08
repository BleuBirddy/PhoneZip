import Foundation
import Photos
import ZIPFoundation

/// What ended up on the drive.
struct DriveCopy {
    let folder: URL
    /// Paths in the zip whose copy on the drive was read back and matched.
    let verified: Set<String>
    /// Paths that didn't make it, with the reason. Their originals are kept.
    let failed: [String]
    /// The phone's zip is removed only when every file arrived intact.
    let zipRemoved: Bool
}

struct DeleteReport {
    var photosDeleted = 0
    var photosDeclined = 0
    var filesDeleted = 0
    var problems: [String] = []
}

/// Remembers the drive the user picked, so next time it is found as soon as
/// it is plugged in. iOS gives apps no list of attached drives; a drive can
/// only be reached through a folder the user picked in Files, and a bookmark
/// keeps that permission for later.
enum DriveStore {
    private static let key = "driveBookmark"

    static func remember(_ url: URL) {
        if let data = try? url.bookmarkData() {
            UserDefaults.standard.set(data, forKey: key)
        }
    }

    /// The remembered drive, if it is plugged in right now.
    static func recall() -> PickedFolder? {
        guard let data = UserDefaults.standard.data(forKey: key) else { return nil }
        var stale = false
        guard let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) else { return nil }
        let folder = PickedFolder(url: url)
        guard (try? url.checkResourceIsReachable()) == true else { return nil }
        if stale { remember(url) }
        return folder
    }

    /// True when the folder is on the phone's own storage. Copying there and
    /// then deleting the originals would leave no copy off the phone at all.
    static func isOnThisPhone(_ url: URL) -> Bool {
        #if targetEnvironment(simulator)
        // The simulator has no USB drives; a folder in Files stands in for one.
        return false
        #else
        let key: Set<URLResourceKey> = [.volumeIdentifierKey]
        guard let picked = try? url.resourceValues(forKeys: key).volumeIdentifier as? NSObject,
              let phone = try? Exporter.documents.resourceValues(forKeys: key).volumeIdentifier as? NSObject
        else { return false }
        return picked.isEqual(phone)
        #endif
    }
}

enum DriveTransfer {
    struct DriveFull: LocalizedError {
        let needed: Int64
        let free: Int64
        var errorDescription: String? {
            let f = ByteCountFormatter()
            return "The drive doesn't have enough space: this export needs \(f.string(fromByteCount: needed)), the drive has \(f.string(fromByteCount: free)) free. Nothing was deleted; try a bigger drive."
        }
    }

    struct DriveGone: LocalizedError {
        var errorDescription: String? {
            "The drive was disconnected, or iOS lost access to it, while copying. Nothing was deleted. Plug it back in, choose it again, and start the copy again."
        }
    }

    struct Mismatch: LocalizedError {
        var errorDescription: String? { "the copy on the drive didn't match the original" }
    }

    // MARK: Copy and check

    /// A new folder on the drive named after the export, never reusing an
    /// existing one. Every part of an export is unzipped into it.
    nonisolated static func makeFolder(named name: String, on drive: PickedFolder) throws -> URL {
        var folder = drive.url.appendingPathComponent(name, isDirectory: true)
        var n = 2
        while FileManager.default.fileExists(atPath: folder.path) {
            folder = drive.url.appendingPathComponent("\(name) (\(n))", isDirectory: true)
            n += 1
        }
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }

    /// Removes a folder made for an export that never got a file into it.
    nonisolated static func removeIfEmpty(_ folder: URL) {
        if (try? FileManager.default.contentsOfDirectory(atPath: folder.path))?.isEmpty == true {
            try? FileManager.default.removeItem(at: folder)
        }
    }

    /// Unzips straight from the phone onto the drive (no copy of the zip on
    /// the drive, which would need double the space), then reads every file
    /// back from the drive and compares it with the checksum stored in the zip.
    nonisolated static func copy(
        zip: URL, into folder: URL,
        progress: @escaping (Int, Int, String) -> Void
    ) throws -> DriveCopy {
        guard isReachable(folder) else { throw DriveGone() }
        let archive = try Archive(url: zip, accessMode: .read)
        let entries = archive.filter { $0.type == .file }

        let needed = entries.reduce(Int64(0)) { $0 + Int64($1.uncompressedSize) }
        // A URL keeps what it last read, and this one serves every part.
        var volume = folder
        volume.removeAllCachedResourceValues()
        if let free = try? volume.resourceValues(forKeys: [.volumeAvailableCapacityKey]).volumeAvailableCapacity,
           Int64(free) < needed + 50_000_000 {
            throw DriveFull(needed: needed, free: Int64(free))
        }

        // A half-finished copy is removed so it can't be mistaken for a
        // backup. Only what this zip added goes; earlier parts stay.
        var created: [URL] = []
        var completed = false
        defer {
            if !completed {
                for url in created.reversed() { try? FileManager.default.removeItem(at: url) }
            }
        }

        var verified = Set<String>()
        var failed: [String] = []
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            progress(index, entries.count, (entry.path as NSString).lastPathComponent)
            guard let dest = safeDestination(entry.path, in: folder) else {
                failed.append("\(entry.path): unsafe path in zip")
                continue
            }
            // Never write over, or later clean up, a file that was already there.
            guard !FileManager.default.fileExists(atPath: dest.path) else {
                failed.append("\(entry.path): a file with that name is already on the drive")
                continue
            }
            do {
                try makeParents(of: dest, in: folder, recording: &created)
                created.append(dest)
                let written = try writePlain(entry, from: archive, to: dest)
                guard written == entry.checksum else { throw Mismatch() }
                flushToDisk(dest)
                let (onDisk, size) = try readBack(dest)
                guard onDisk == entry.checksum, size == entry.uncompressedSize else { throw Mismatch() }
                verified.insert(entry.path)
            } catch {
                if Exporter.isOutOfSpace(error) { throw DriveFull(needed: needed, free: 0) }
                // A drive that went away fails every file after it; stop and
                // say so, instead of listing each file as a bad copy.
                if !isReachable(folder) { throw DriveGone() }
                // A bad or half-written copy must not stay on the drive,
                // where it would pass for the backup of that file.
                try? FileManager.default.removeItem(at: dest)
                failed.append("\(entry.path): \(error.localizedDescription)")
            }
        }
        progress(entries.count, entries.count, "")
        completed = true

        let zipRemoved = failed.isEmpty && (try? FileManager.default.removeItem(at: zip)) != nil
        return DriveCopy(folder: folder, verified: verified, failed: failed, zipRemoved: zipRemoved)
    }

    /// Unzips one file without ZIPFoundation's `extract(_:to:)`, which also
    /// sets Unix permissions on the new file and fails the whole file if the
    /// drive refuses. exFAT and FAT drives have no such permissions, and on
    /// iOS that refusal can fail every file even though its bytes were
    /// written. The date is still copied, if the drive takes it.
    private static func writePlain(_ entry: Entry, from archive: Archive, to dest: URL) throws -> CRC32 {
        let fd = open(dest.path, O_WRONLY | O_CREAT | O_EXCL, 0o644)
        guard fd >= 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO, userInfo: [NSFilePathErrorKey: dest.path])
        }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        let checksum = try archive.extract(entry) { try handle.write(contentsOf: $0) }
        try handle.close()
        if let date = entry.fileAttributes[.modificationDate] as? Date {
            try? FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: dest.path)
        }
        return checksum
    }

    /// Reads every file back out of a finished zip and checks it against the
    /// checksum stored when it went in. Only what reads back correctly may
    /// have its original deleted while the zip is the copy.
    nonisolated static func verifyZip(_ zip: URL, progress: (Int, Int, String) -> Void) throws -> Set<String> {
        let archive = try Archive(url: zip, accessMode: .read)
        let entries = archive.filter { $0.type == .file }
        var good = Set<String>()
        for (index, entry) in entries.enumerated() {
            try Task.checkCancellation()
            progress(index, entries.count, (entry.path as NSString).lastPathComponent)
            if let crc = try? archive.extract(entry, skipCRC32: false, consumer: { _ in }), crc == entry.checksum {
                good.insert(entry.path)
            }
        }
        progress(entries.count, entries.count, "")
        return good
    }

    /// Whether the export folder on the drive can still be reached.
    nonisolated static func isReachable(_ folder: URL) -> Bool {
        var isDirectory: ObjCBool = false
        return (try? folder.checkResourceIsReachable()) == true
            && FileManager.default.fileExists(atPath: folder.path, isDirectory: &isDirectory) && isDirectory.boolValue
    }

    /// Creates the folders above `dest`, noting each new one so a cancelled
    /// part can take them away again.
    private static func makeParents(of dest: URL, in folder: URL, recording created: inout [URL]) throws {
        var missing: [URL] = []
        var parent = dest.deletingLastPathComponent()
        // Plain paths on both sides, as in `safeDestination`: a standardized
        // folder can be eight characters shorter ("/private" dropped).
        while parent.path.count > folder.path.count, !FileManager.default.fileExists(atPath: parent.path) {
            missing.append(parent)
            parent = parent.deletingLastPathComponent()
        }
        for dir in missing.reversed() {
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
            created.append(dir)
        }
    }

    /// Where an entry goes, or nil if its path would escape the folder
    /// ("../" tricks). Our own zips never contain those, but the check is cheap.
    ///
    /// Checking the parts is enough: with no leading "/" and no empty, "." or
    /// ".." part, the joined path can only point inside `folder`. Don't
    /// standardize both sides and compare prefixes instead. `standardizedFileURL`
    /// drops a leading "/private" only when the shorter path already exists, so
    /// a drive folder (which exists) comes back as "/var/…" while a file not yet
    /// written stays "/private/var/…". USB drives on iOS are reached through
    /// /private/var/…, so that check refused every file on a real drive.
    static func safeDestination(_ path: String, in folder: URL) -> URL? {
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        guard !path.hasPrefix("/"), !parts.contains(where: { $0.isEmpty || $0 == "." || $0 == ".." }) else { return nil }
        return folder.appendingPathComponent(path, isDirectory: false)
    }

    /// Asks the drive to actually store the file, not just hold it in a write
    /// cache that is lost if the drive is unplugged.
    private static func flushToDisk(_ url: URL) {
        guard let handle = try? FileHandle(forWritingTo: url) else { return }
        if fcntl(handle.fileDescriptor, F_FULLFSYNC) != 0 { fsync(handle.fileDescriptor) }
        try? handle.close()
    }

    /// Reads the file back from the drive, bypassing the cache (otherwise iOS
    /// may hand back the bytes it just wrote from memory, proving nothing).
    private static func readBack(_ url: URL) throws -> (CRC32, UInt64) {
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        _ = fcntl(handle.fileDescriptor, F_NOCACHE, 1)
        var crc: CRC32 = 0
        var size: UInt64 = 0
        // Each chunk is freed as soon as it is counted; without the pool a
        // multi-gigabyte video can pile up in memory until iOS ends the app.
        var more = true
        while more {
            more = try autoreleasepool {
                guard let chunk = try handle.read(upToCount: 4 << 20), !chunk.isEmpty else { return false }
                crc = chunk.crc32(checksum: crc)
                size += UInt64(chunk.count)
                return true
            }
        }
        return (crc, size)
    }

    // MARK: Deleting originals

    /// Photos whose every exported file is verified on the drive, at full
    /// quality. Anything Save Space re-encoded is never deleted.
    static func deletableAssets(_ manifest: ExportManifest, verified: Set<String>) -> [String] {
        manifest.assetPaths.compactMap { id, paths in
            // Every file the photo has must have been exported: an export that
            // stopped early may have copied a Live Photo's still but not its video.
            !manifest.incompleteAssets.contains(id) && !manifest.shrunkAssets.contains(id)
                && paths.count == manifest.expectedFiles[id]
                && paths.allSatisfy(verified.contains) ? id : nil
        }
    }

    /// Each document once, even when it was exported twice (the same folder
    /// picked twice, or a folder and one inside it).
    static func deletableFiles(_ manifest: ExportManifest, verified: Set<String>) -> [URL] {
        var seen = Set<String>()
        return manifest.files.compactMap { path, url in
            verified.contains(path) && seen.insert(url.standardizedFileURL.path).inserted ? url : nil
        }
    }

    /// True when something was changed after the date recorded at export.
    /// With no recorded date there is nothing to compare, so it counts as unchanged.
    static func isNewer(_ now: Date?, than recorded: Date?) -> Bool {
        guard let now, let recorded else { return false }
        return abs(now.timeIntervalSince(recorded)) > 0.001
    }

    /// `checked` are the paths with a checked copy: on the drive in `folder`,
    /// or inside a checked zip on this iPhone (`inZips`: path → zip).
    static func deleteOriginals(_ manifest: ExportManifest, verified checked: Set<String>, on folder: URL?,
                                inZips: [String: URL] = [:]) async -> DeleteReport {
        var report = DeleteReport()

        // Checked earlier isn't enough: the drive may have been unplugged, or
        // the zip deleted, since. Only a copy that is still there counts.
        let driveThere = folder.map(isReachable) ?? false
        let verified = checked.filter { path in
            if let zip = inZips[path], FileManager.default.fileExists(atPath: zip.path) { return true }
            guard driveThere, let folder else { return false }
            return FileManager.default.fileExists(atPath: folder.appendingPathComponent(path).path)
        }
        if verified.count < checked.count {
            report.problems.append("\(checked.count - verified.count) file(s) no longer have their copy (drive unplugged, or the zip removed?), so their originals were kept.")
        }

        let ids = deletableAssets(manifest, verified: verified)
        if !ids.isEmpty {
            // Photos synced from a computer can't be deleted on the phone, and
            // a single one of them makes iOS refuse the whole request.
            var assets: [PHAsset] = []
            var locked = 0
            var edited = 0
            // Hidden photos and burst frames were exported, so they must be found here too.
            let options = PHFetchOptions()
            options.includeHiddenAssets = true
            options.includeAllBurstAssets = true
            PHAsset.fetchAssets(withLocalIdentifiers: ids, options: options).enumerateObjects { asset, _, _ in
                if !asset.canPerform(.delete) {
                    locked += 1
                } else if isNewer(asset.modificationDate, than: manifest.assetDates[asset.localIdentifier]) {
                    edited += 1
                } else {
                    assets.append(asset)
                }
            }
            if edited > 0 {
                report.problems.append(edited == 1
                    ? "1 photo or video was changed after it was copied, so it was kept. Export again to copy the new version."
                    : "\(edited) photos and videos were changed after they were copied, so they were kept. Export again to copy the new versions.")
            }
            if locked > 0 {
                report.problems.append("\(locked) photo(s) can't be deleted on this iPhone (synced from a computer), so they were kept.")
            }
            if !assets.isEmpty { do {
                // iOS shows its own "Allow PhoneZip to delete N photos?" prompt
                // here; apps can't skip it. Deleted photos go to Recently Deleted.
                try await PHPhotoLibrary.shared().performChanges {
                    PHAssetChangeRequest.deleteAssets(assets as NSFastEnumeration)
                }
                report.photosDeleted = assets.count
            } catch {
                if (error as? PHPhotosError)?.code == .userCancelled {
                    report.photosDeclined = assets.count
                } else {
                    report.problems.append("Photos: \(error.localizedDescription)")
                }
            } }
        }

        // A document edited after it was copied is newer than its copy.
        var datesByFile: [String: Date] = [:]
        for (path, url) in manifest.files { datesByFile[url.standardizedFileURL.path] = manifest.fileDates[path] }
        var changed = 0
        var emptied = Set<URL>()
        for url in deletableFiles(manifest, verified: verified) {
            if isNewer(FolderSource.modificationDate(url), than: datesByFile[url.standardizedFileURL.path]) {
                changed += 1
                continue
            }
            do {
                try delete(url)
                report.filesDeleted += 1
                emptied.insert(url.deletingLastPathComponent())
            } catch {
                report.problems.append("\(url.lastPathComponent): \(error.localizedDescription)")
            }
        }
        if changed > 0 {
            report.problems.append(changed == 1
                ? "1 file was changed after it was copied, so it was kept. Export again to copy the new version."
                : "\(changed) files were changed after they were copied, so they were kept. Export again to copy the new versions.")
        }
        removeEmptyFolders(emptied, inside: manifest.fileRoots)
        return report
    }

    /// Removes folders the deletion left empty, so the picked folder doesn't
    /// keep a tree of empty subfolders that looks as if nothing was deleted.
    /// Only folders inside a picked folder go; the picked folder itself stays,
    /// and a folder with anything left in it is never touched.
    private static func removeEmptyFolders(_ folders: Set<URL>, inside roots: [URL]) {
        let rootPaths = roots.map { $0.standardizedFileURL.resolvingSymlinksInPath().path }
        // Deepest first, so a parent is looked at after its children.
        for start in folders.sorted(by: { $0.pathComponents.count > $1.pathComponents.count }) {
            var dir = start.standardizedFileURL.resolvingSymlinksInPath()
            while rootPaths.contains(where: { dir.path.hasPrefix($0 + "/") }),
                  (try? FileManager.default.contentsOfDirectory(atPath: dir.path))?.isEmpty == true {
                guard (try? delete(dir)) != nil else { break }
                dir = dir.deletingLastPathComponent()
            }
        }
    }

    /// Moves the file to Files' Recently Deleted where the location supports
    /// it, else removes it.
    private static func delete(_ url: URL) throws {
        // Locations like On My iPhone and iCloud Drive coordinate the move to
        // Recently Deleted themselves. Wrapping it in our own coordinator
        // deadlocks: each side waits for the other's claim on the same file.
        if (try? FileManager.default.trashItem(at: url, resultingItemURL: nil)) != nil { return }

        // No trash there: delete for good, coordinated so iCloud Drive and
        // other apps with the file open stay in step.
        var coordinatorError: NSError?
        var deleteError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forDeleting, error: &coordinatorError) { target in
            do { try FileManager.default.removeItem(at: target) } catch { deleteError = error }
        }
        if let error = coordinatorError ?? deleteError { throw error }
    }
}
