import Foundation

/// One thing to put in the zip. Photos and files are fetched differently, but
/// the zip writer only needs "give me a local file, then I'll add it".
enum ExportItem {
    case photoResource(PhotoSource.Item)
    case file(url: URL, pathInZip: String)
}

/// What an export put in the zip and where each file came from. Deleting
/// originals later is driven only by this list, so nothing that wasn't
/// exported (or failed to export) can be deleted.
struct ExportManifest {
    /// Photo library item → every path in the zip that belongs to it.
    var assetPaths: [String: [String]] = [:]
    /// Photos with at least one file that failed to export. Never deleted.
    var incompleteAssets = Set<String>()
    /// Photos with at least one file re-encoded by Save Space. The drive only
    /// has a lower-quality copy, so these are never deleted from the phone.
    var shrunkAssets = Set<String>()
    /// Photo library item → how many files it has to export. A photo is only
    /// deleted once that many are copied: an export that stops between two
    /// parts can leave a Live Photo's still on the drive and its video not.
    var expectedFiles: [String: Int] = [:]
    /// Photo library item → when it was last changed, as it was listed. A
    /// photo edited since then is newer than its copy and is kept.
    var assetDates: [String: Date] = [:]
    /// Path in the zip → the document it was copied from.
    var files: [String: URL] = [:]
    /// Path in the zip → when that document was last changed, as it was
    /// copied. A document edited since then is kept, not deleted.
    var fileDates: [String: Date] = [:]
    /// The folders the user picked. Folders that deleting leaves empty are
    /// removed, but never these or anything outside them.
    var fileRoots: [URL] = []

    /// Combines the parts of an export that went out as several zips. A photo
    /// split across two parts keeps all its paths, so it is still deleted
    /// only when every one of them is on the drive.
    mutating func merge(_ other: ExportManifest) {
        for (id, paths) in other.assetPaths { assetPaths[id, default: []] += paths }
        incompleteAssets.formUnion(other.incompleteAssets)
        shrunkAssets.formUnion(other.shrunkAssets)
        expectedFiles.merge(other.expectedFiles) { max($0, $1) }
        assetDates.merge(other.assetDates) { old, _ in old }
        files.merge(other.files) { _, new in new }
        fileDates.merge(other.fileDates) { _, new in new }
        fileRoots += other.fileRoots.filter { !fileRoots.contains($0) }
    }
}

/// A run of batches as saved on disk, so it can carry on if iOS closes the
/// app between two parts. Only what is in a checked zip is recorded as done;
/// anything else is tried again.
struct BatchProgress: Codable {
    var name: String
    var photos: Bool
    var videos: Bool
    /// nil when Save Space was off.
    var keepOriginalVideos: Bool?
    /// The picked folders, as bookmarks that keep the permission to read them.
    var folders: [Data]
    var limitedPhotoAccess: Bool
    /// File names in Documents of the finished parts, and their total size.
    var zips: [String] = []
    var bytes: Int64 = 0
    var done: Set<String> = []
    /// The zip being written. Still set after a relaunch, it is half a zip.
    var building: String?

    static let file = URL.applicationSupportDirectory.appendingPathComponent("batches.json")

    static func load() -> BatchProgress? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(BatchProgress.self, from: $0) }
    }

    func save() {
        try? FileManager.default.createDirectory(at: .applicationSupportDirectory, withIntermediateDirectories: true)
        try? JSONEncoder().encode(self).write(to: Self.file, options: .atomic)
    }

    static func forget() {
        try? FileManager.default.removeItem(at: file)
    }
}

extension ExportItem {
    /// Tells a file apart across launches. A file changed since it was zipped
    /// gets a new key, so it is zipped again.
    /// `copied` is a document's date as read when it was copied; without it
    /// the date on disk now is used.
    func resumeKey(copied: Date? = nil) -> String {
        switch self {
        case .photoResource(let photo):
            return "photo|\(photo.assetID)|\(photo.resource.type.rawValue)|\(photo.modified?.timeIntervalSince1970 ?? 0)"
        case .file(let url, let path):
            let changed = (copied ?? FolderSource.modificationDate(url))?.timeIntervalSince1970 ?? 0
            return "file|\(path)|\(expectedSizes.source)|\(changed)"
        }
    }

    /// Photos count once however many files they have (Live Photo video, RAW,
    /// original), so a batch of 500 means 500 things in Photos.
    var unit: String {
        switch self {
        case .photoResource(let photo): "asset:" + photo.assetID
        case .file(let url, _): "file:" + url.path
        }
    }

    var displayName: String {
        switch self {
        case .photoResource(let photo): (photo.pathInZip as NSString).lastPathComponent
        case .file(let url, _): url.lastPathComponent
        }
    }

    var pathInZip: String {
        switch self {
        case .photoResource(let photo): photo.pathInZip
        case .file(_, let path): path
        }
    }

    /// Before fetching it: the size it is now, and the size expected to go in
    /// the zip (smaller when Save Space re-encodes it). 0 when unknown.
    var expectedSizes: (source: Int64, zipped: Int64) {
        switch self {
        case .photoResource(let photo):
            let source = PhotoSource.reportedSize(photo.resource)
            return (source, photo.shrink.map { Shrinker.expectedSize($0, of: source, seconds: photo.seconds) } ?? source)
        case .file(let url, _):
            let size = Int64((try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0)
            return (size, size)
        }
    }
}

/// Hands out unique paths inside the zip. Two photos named IMG_0001.HEIC in the
/// same month (common after a phone reset) would otherwise overwrite each other.
struct ZipPathAllocator {
    private var used = Set<String>()

    /// exFAT and FAT drives (and Windows) refuse names with \ : * ? " < > |
    /// or control characters, and names ending in a dot or space. iOS allows
    /// them, so such a file would fail to copy. They become "_" here; the
    /// file on the phone keeps its name.
    static func portable(_ path: String) -> String {
        let banned = Set("\\:*?\"<>|")
        return path.split(separator: "/", omittingEmptySubsequences: false).map { part -> String in
            var name = String(part.map { banned.contains($0) || $0.unicodeScalars.allSatisfy { $0.value < 0x20 } ? "_" : $0 })
            let kept = name.reversed().drop { $0 == "." || $0 == " " }.count
            if kept < name.count { name = String(name.prefix(kept)) + String(repeating: "_", count: name.count - kept) }
            return name
        }.joined(separator: "/")
    }

    mutating func unique(_ path: String) -> String {
        // Apple file systems hand back "é" as e + a separate accent mark.
        // Windows and many zip tools expect the single-character form, and
        // otherwise show "Cafe??" or treat two spellings as different files.
        let path = Self.portable(path.precomposedStringWithCanonicalMapping)
        guard used.contains(path.lowercased()) else {
            used.insert(path.lowercased())
            return path
        }
        let ns = path as NSString
        let ext = ns.pathExtension
        let stem = ns.deletingPathExtension
        var n = 2
        while true {
            let candidate = ext.isEmpty ? "\(stem) (\(n))" : "\(stem) (\(n)).\(ext)"
            if !used.contains(candidate.lowercased()) {
                used.insert(candidate.lowercased())
                return candidate
            }
            n += 1
        }
    }
}
