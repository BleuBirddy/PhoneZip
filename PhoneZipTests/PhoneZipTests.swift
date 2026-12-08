import ImageIO
import UniformTypeIdentifiers
import XCTest
import zlib
@testable import PhoneZip

/// The paths that decide whether an original may be deleted, and the failures
/// that are hard to produce by hand (a damaged zip, a bad copy on the drive).
final class PhoneZipTests: XCTestCase {
    private var temp: URL!

    override func setUpWithError() throws {
        temp = FileManager.default.temporaryDirectory.appendingPathComponent("tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
    }

    override func tearDown() {
        try? FileManager.default.removeItem(at: temp)
    }

    // MARK: What may be deleted

    func testPhotoIsDeletableOnlyWhenEveryFileWasExportedAndChecked() {
        var manifest = ExportManifest()
        manifest.expectedFiles = ["live": 2, "split": 2, "plain": 1, "shrunk": 1, "skipped": 1]
        manifest.assetPaths = [
            "live": ["a.HEIC", "a.MOV"],
            // The export stopped between two parts: the still got out, the video never did.
            "split": ["b.HEIC"],
            "plain": ["c.JPG"],
            "shrunk": ["d.HEIC"],
            "skipped": ["e.JPG"],
        ]
        manifest.shrunkAssets = ["shrunk"]
        manifest.incompleteAssets = ["skipped"]
        let all: Set<String> = ["a.HEIC", "a.MOV", "b.HEIC", "c.JPG", "d.HEIC", "e.JPG"]

        XCTAssertEqual(Set(DriveTransfer.deletableAssets(manifest, verified: all)), ["live", "plain"])
        // One of a photo's files failed its check on the drive.
        XCTAssertEqual(Set(DriveTransfer.deletableAssets(manifest, verified: all.subtracting(["a.MOV"]))), ["plain"])
        XCTAssertTrue(DriveTransfer.deletableAssets(manifest, verified: []).isEmpty)
    }

    func testPhotoWithNoExpectedCountIsNeverDeletable() {
        var manifest = ExportManifest()
        manifest.assetPaths = ["x": ["x.JPG"]]
        XCTAssertTrue(DriveTransfer.deletableAssets(manifest, verified: ["x.JPG"]).isEmpty)
    }

    func testMergingPartsKeepsAPhotoSplitAcrossThemWhole() {
        var whole = ExportManifest()
        whole.expectedFiles = ["live": 2]
        var part1 = ExportManifest(), part2 = ExportManifest()
        part1.assetPaths = ["live": ["a.HEIC"]]
        part2.assetPaths = ["live": ["a.MOV"]]

        whole.merge(part1)
        XCTAssertTrue(DriveTransfer.deletableAssets(whole, verified: ["a.HEIC"]).isEmpty)
        whole.merge(part2)
        XCTAssertEqual(DriveTransfer.deletableAssets(whole, verified: ["a.HEIC", "a.MOV"]), ["live"])
    }

    func testDocumentExportedTwiceIsDeletedOnce() {
        var manifest = ExportManifest()
        let url = URL(fileURLWithPath: "/docs/a.txt")
        manifest.files = ["Documents/One/a.txt": url, "Documents/Two/a.txt": url]
        XCTAssertEqual(DriveTransfer.deletableFiles(manifest, verified: Set(manifest.files.keys)), [url])
    }

    func testChangedSinceExport() {
        let then = Date(timeIntervalSince1970: 1_000_000)
        XCTAssertFalse(DriveTransfer.isNewer(then, than: then))
        XCTAssertTrue(DriveTransfer.isNewer(then.addingTimeInterval(5), than: then))
        XCTAssertFalse(DriveTransfer.isNewer(then, than: nil))
        XCTAssertFalse(DriveTransfer.isNewer(nil, than: then))
    }

    func testDeletingKeepsChangedDocumentsAndOnesWhoseCopyIsGone() async throws {
        let source = temp.appendingPathComponent("source"), drive = temp.appendingPathComponent("drive")
        for dir in [source, drive] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        var manifest = ExportManifest()
        for name in ["same.txt", "edited.txt", "nocopy.txt"] {
            let file = source.appendingPathComponent(name)
            try Data(name.utf8).write(to: file)
            manifest.files[name] = file
            manifest.fileDates[name] = FolderSource.modificationDate(file)
            if name != "nocopy.txt" { try Data(name.utf8).write(to: drive.appendingPathComponent(name)) }
        }
        try FileManager.default.setAttributes([.modificationDate: Date().addingTimeInterval(60)],
                                              ofItemAtPath: source.appendingPathComponent("edited.txt").path)

        let report = await DriveTransfer.deleteOriginals(manifest, verified: Set(manifest.files.keys), on: drive)

        XCTAssertEqual(report.filesDeleted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("same.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("edited.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("nocopy.txt").path))
        XCTAssertEqual(report.problems.count, 2, "\(report.problems)")
    }

    // MARK: Names a drive can store

    func testNamesAreMadeSafeForExFATDrives() {
        XCTAssertEqual(ZipPathAllocator.portable("Documents/Notes: 1/What? *draft*.txt"), "Documents/Notes_ 1/What_ _draft_.txt")
        XCTAssertEqual(ZipPathAllocator.portable("a/b<c>|\"d\"\\e"), "a/b_c___d__e")
        XCTAssertEqual(ZipPathAllocator.portable("Folder ./file."), "Folder__/file_")
        XCTAssertEqual(ZipPathAllocator.portable("Photo Library/Photos/2024/2024-05/IMG_0001.HEIC"),
                       "Photo Library/Photos/2024/2024-05/IMG_0001.HEIC")
        XCTAssertEqual(ZipPathAllocator.portable("Café/naïve — résumé.pdf"), "Café/naïve — résumé.pdf")
    }

    func testNamesThatBecomeEqualStayApart() {
        var paths = ZipPathAllocator()
        XCTAssertEqual(paths.unique("Documents/a?.txt"), "Documents/a_.txt")
        XCTAssertEqual(paths.unique("Documents/a*.txt"), "Documents/a_ (2).txt")
    }

    // MARK: A damaged zip, a bad copy

    func testCheckingAZipFindsADamagedFile() throws {
        let zip = temp.appendingPathComponent("damaged.zip")
        try writeZip([("good.txt", Data("all fine".utf8)), ("bad.txt", Data("about to be damaged".utf8))],
                     to: zip, damaging: "bad.txt")
        XCTAssertEqual(try DriveTransfer.verifyZip(zip) { _, _, _ in }, ["good.txt"])
    }

    func testBadCopyIsNotLeftOnTheDriveAndTheZipIsKept() throws {
        let zip = temp.appendingPathComponent("damaged.zip"), drive = temp.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try writeZip([("Photos/good.txt", Data("all fine".utf8)), ("Photos/bad.txt", Data("about to be damaged".utf8))],
                     to: zip, damaging: "Photos/bad.txt")

        let copy = try DriveTransfer.copy(zip: zip, into: drive) { _, _, _ in }

        XCTAssertEqual(copy.verified, ["Photos/good.txt"])
        XCTAssertEqual(copy.failed.count, 1)
        XCTAssertFalse(copy.zipRemoved)
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))
        XCTAssertEqual(try Data(contentsOf: drive.appendingPathComponent("Photos/good.txt")), Data("all fine".utf8))
        XCTAssertFalse(FileManager.default.fileExists(atPath: drive.appendingPathComponent("Photos/bad.txt").path))
    }

    func testCleanCopyIsCheckedAndTheZipRemoved() throws {
        let zip = temp.appendingPathComponent("clean.zip"), drive = temp.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try writeZip([("a.txt", Data("one".utf8)), ("sub/b.txt", Data("two".utf8))], to: zip)

        let copy = try DriveTransfer.copy(zip: zip, into: drive) { _, _, _ in }

        XCTAssertEqual(copy.verified, ["a.txt", "sub/b.txt"])
        XCTAssertTrue(copy.failed.isEmpty)
        XCTAssertTrue(copy.zipRemoved)
        XCTAssertFalse(FileManager.default.fileExists(atPath: zip.path))
    }

    func testFileAlreadyOnTheDriveIsNeitherReplacedNorCounted() throws {
        let zip = temp.appendingPathComponent("clash.zip"), drive = temp.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try Data("was here first".utf8).write(to: drive.appendingPathComponent("a.txt"))
        try writeZip([("a.txt", Data("from the phone".utf8))], to: zip)

        let copy = try DriveTransfer.copy(zip: zip, into: drive) { _, _, _ in }

        XCTAssertTrue(copy.verified.isEmpty)
        XCTAssertEqual(copy.failed.count, 1)
        XCTAssertEqual(try Data(contentsOf: drive.appendingPathComponent("a.txt")), Data("was here first".utf8))
    }

    // MARK: Paths in the zip

    func testEntryPathsThatCouldEscapeTheFolderAreRefused() {
        let folder = URL(fileURLWithPath: "/private/var/drive/Export", isDirectory: true)
        for path in ["../x.txt", "a/../../x.txt", "..", "/etc/x.txt", "a//b.txt", "./a.txt", "a/./b.txt", "a/", ""] {
            XCTAssertNil(DriveTransfer.safeDestination(path, in: folder), path)
        }
        // Dots inside a name are just part of the name.
        XCTAssertEqual(DriveTransfer.safeDestination("Notes/v1..2.txt", in: folder)?.path,
                       "/private/var/drive/Export/Notes/v1..2.txt")
        // The folder's own spelling is kept, even where no such folder exists.
        XCTAssertEqual(DriveTransfer.safeDestination("Photos/2024/2024-05/IMG_0001.HEIC", in: folder)?.path,
                       "/private/var/drive/Export/Photos/2024/2024-05/IMG_0001.HEIC")
    }

    /// USB drives on iOS are reached through /private/var/…. Standardizing
    /// shortens an existing folder there to /var/… but leaves a file not yet
    /// written as /private/var/…, and comparing the two once refused every file
    /// on a real drive as an "unsafe path in zip" (the simulator has no
    /// /private in its paths, so nothing else here caught it).
    func testCopyWorksWhenTheDrivePathStartsWithPrivate() throws {
        let drive = try privateFolder()
        defer { try? FileManager.default.removeItem(at: drive) }
        try XCTSkipIf(drive.standardizedFileURL.path == drive.path,
                      "Foundation no longer shortens \(drive.path), so the case that broke can't be set up here")
        let zip = temp.appendingPathComponent("live.zip")
        try writeZip([("Photos/2024/2024-05/IMG_0001.HEIC", Data("still".utf8)),
                      ("Photos/2024/2024-05/IMG_0001.MOV", Data("video".utf8))], to: zip)

        let copy = try DriveTransfer.copy(zip: zip, into: drive) { _, _, _ in }

        XCTAssertTrue(copy.failed.isEmpty, copy.failed.joined(separator: "\n"))
        XCTAssertEqual(copy.verified, ["Photos/2024/2024-05/IMG_0001.HEIC", "Photos/2024/2024-05/IMG_0001.MOV"])
        XCTAssertTrue(copy.zipRemoved)
        XCTAssertEqual(try Data(contentsOf: drive.appendingPathComponent("Photos/2024/2024-05/IMG_0001.MOV")),
                       Data("video".utf8))
    }

    /// A new, empty folder spelled with a leading /private that can also be
    /// reached without it: under the app's own tmp on a device (/var is a link
    /// to /private/var), under /tmp in the simulator (which runs on the Mac).
    private func privateFolder() throws -> URL {
        let name = "drive-" + UUID().uuidString
        let base: String
        if temp.path.hasPrefix("/private/") {
            base = temp.path
        } else if temp.path.hasPrefix("/var/") {
            base = "/private" + temp.path
        } else {
            base = "/private/tmp"
        }
        let folder = URL(fileURLWithPath: base, isDirectory: true).appendingPathComponent(name, isDirectory: true)
        do {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        } catch {
            throw XCTSkip("can't make a folder under \(base): \(error.localizedDescription)")
        }
        return folder
    }

    // MARK: Listing documents

    func testFolderListingSkipsHiddenFilesAndKeepsSubfolders() throws {
        let root = temp.appendingPathComponent("Work")
        for dir in ["sub/.cache", "other", "last"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(dir), withIntermediateDirectories: true)
        }
        // A hidden file used to make the walker skip a whole neighbouring folder.
        for name in ["a.txt", "sub/b.txt", ".DS_Store", "sub/.cache/junk", "sub/.hidden", "other/c.txt",
                     "other/.DS_Store", "last/d.txt", "what?.txt"] {
            try Data(name.utf8).write(to: root.appendingPathComponent(name))
        }
        var paths = ZipPathAllocator()
        let items = FolderSource.items(in: [PickedFolder(url: root)], paths: &paths)

        let names = Set(items.map { ($0.pathInZip as NSString).lastPathComponent })
        XCTAssertEqual(names, ["a.txt", "b.txt", "c.txt", "d.txt", "what_.txt"])
        XCTAssertTrue(items.contains { $0.pathInZip.hasSuffix("Work/sub/b.txt") })
        XCTAssertTrue(items.allSatisfy { $0.pathInZip.hasPrefix("Documents/") })
    }

    func testPhoneZipsOwnFolderIsNeverExported() throws {
        let marker = Exporter.documents.appendingPathComponent("test-marker-\(UUID().uuidString).zip")
        try Data("zip".utf8).write(to: marker)
        defer { try? FileManager.default.removeItem(at: marker) }
        var paths = ZipPathAllocator()
        XCTAssertTrue(FolderSource.items(in: [PickedFolder(url: Exporter.documents)], paths: &paths).isEmpty)
    }

    func testDeletingRemovesEmptiedSubfoldersButNotThePickedFolder() async throws {
        let root = temp.appendingPathComponent("Picked"), drive = temp.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: root.appendingPathComponent("sub/deeper"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("kept"), withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        var manifest = ExportManifest()
        manifest.fileRoots = [root]
        let file = root.appendingPathComponent("sub/deeper/x.txt")
        try Data("x".utf8).write(to: file)
        try Data("stays".utf8).write(to: root.appendingPathComponent("kept/not-exported.txt"))
        try Data("x".utf8).write(to: drive.appendingPathComponent("x.txt"))
        manifest.files["x.txt"] = file

        let report = await DriveTransfer.deleteOriginals(manifest, verified: ["x.txt"], on: drive)

        XCTAssertEqual(report.filesDeleted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: root.appendingPathComponent("sub").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.appendingPathComponent("kept/not-exported.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: root.path))
    }

    func testNothingIsDeletedWhenTheDriveIsGone() async throws {
        let file = temp.appendingPathComponent("doc.txt")
        try Data("doc".utf8).write(to: file)
        var manifest = ExportManifest()
        manifest.files["doc.txt"] = file

        let report = await DriveTransfer.deleteOriginals(manifest, verified: ["doc.txt"],
                                                         on: temp.appendingPathComponent("unplugged"))

        XCTAssertEqual(report.filesDeleted, 0)
        XCTAssertTrue(FileManager.default.fileExists(atPath: file.path))
        XCTAssertEqual(report.problems.count, 1)
    }

    // MARK: The drive going away, or the user cancelling

    func testCopyStopsWhenTheDriveIsNotThere() throws {
        let zip = temp.appendingPathComponent("a.zip")
        try writeZip([("a.txt", Data("one".utf8))], to: zip)
        XCTAssertThrowsError(try DriveTransfer.copy(zip: zip, into: temp.appendingPathComponent("unplugged")) { _, _, _ in }) {
            XCTAssertTrue($0 is DriveTransfer.DriveGone)
        }
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))
    }

    func testCancelledCopyLeavesNothingHalfDoneOnTheDrive() async throws {
        let zip = temp.appendingPathComponent("a.zip"), drive = temp.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try Data("an earlier part".utf8).write(to: drive.appendingPathComponent("earlier.txt"))
        try writeZip([("p/a.txt", Data("one".utf8)), ("p/b.txt", Data("two".utf8)), ("p/c.txt", Data("three".utf8))], to: zip)

        let task = Task.detached {
            try DriveTransfer.copy(zip: zip, into: drive) { done, _, _ in
                if done == 1 { withUnsafeCurrentTask { $0?.cancel() } }
            }
        }
        do {
            _ = try await task.value
            XCTFail("the copy should have been cancelled")
        } catch {
            XCTAssertTrue(error is CancellationError)
        }
        // Only what this zip added is taken away; an earlier part stays.
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: drive.path), ["earlier.txt"])
        XCTAssertTrue(FileManager.default.fileExists(atPath: zip.path))
    }

    // MARK: Save Space

    func testAnimatedImageIsNotFlattenedToAStill() throws {
        let gif = temp.appendingPathComponent("animated.gif")
        try writeImage(frames: 3, type: .gif, to: gif)
        XCTAssertThrowsError(try Shrinker.shrinkPhoto(gif, to: temp.appendingPathComponent("out.HEIC")))
    }

    func testStillPhotoIsReEncodedAsHEIC() throws {
        let png = temp.appendingPathComponent("still.png"), heic = temp.appendingPathComponent("still.HEIC")
        try writeImage(frames: 1, type: .png, to: png)
        do {
            try Shrinker.shrinkPhoto(png, to: heic)
        } catch let error as Shrinker.Failed where error.reason.contains("HEIC") {
            throw XCTSkip("This simulator can't encode HEIC: \(error.reason)")
        }
        let image = try XCTUnwrap(CGImageSourceCreateWithURL(heic as CFURL, nil))
        XCTAssertEqual(CGImageSourceGetType(image) as String?, UTType.heic.identifier)
    }

    // MARK: Space for a zip kept on the phone

    func testEstimateAddsUpTheFilesInAPickedFolder() throws {
        let folder = try pickedFolder(["big.bin": 300_000, "sub/mid.bin": 200_000, "small.bin": 100_000])
        var paths = ZipPathAllocator()
        let items = FolderSource.items(in: [folder], paths: &paths)

        let roomy = Exporter.estimate(items, free: 900_000)
        XCTAssertEqual(roomy.bytes, 600_000)
        XCTAssertEqual(roomy.largest, 300_000)
        XCTAssertEqual(roomy.peak, 600_000)
        XCTAssertEqual(roomy.peakName, "big.bin")
        // Everything, plus the biggest file a second time.
        XCTAssertEqual(roomy.needed, 900_000)
        XCTAssertTrue(roomy.fits)

        let tight = Exporter.estimate(items, free: 899_999)
        XCTAssertFalse(tight.fits)
        XCTAssertTrue(tight.canBatch)
        XCTAssertEqual(tight.batches, 2)
        XCTAssertTrue(Exporter.estimate(items, free: 600_000).canBatch)
        XCTAssertFalse(Exporter.estimate(items, free: 599_999).canBatch)
    }

    func testWhatCountsAsRunningOutOfSpace() {
        let margin = Exporter.minimumFreeBytes
        func full(spaceError: Bool = false, code: Int32 = 0, writeFailed: Bool = false, free: Int64) -> Bool {
            Exporter.ranOutOfSpace(isSpaceError: spaceError, code: code, writeFailed: writeFailed, free: free)
        }
        let plenty = margin + 1_000_000
        XCTAssertTrue(full(spaceError: true, free: plenty))
        XCTAssertTrue(full(code: ENOSPC, free: plenty))
        // A write that failed without saying why: full only if all but nothing is left.
        XCTAssertTrue(full(writeFailed: true, free: Exporter.nearlyFullBytes - 1))
        XCTAssertFalse(full(writeFailed: true, free: Exporter.nearlyFullBytes))
        // Tight, but with room to spare: that write failed for another reason.
        XCTAssertFalse(full(code: EIO, writeFailed: true, free: margin))
        // Short of room, but something else went wrong.
        XCTAssertFalse(full(code: EIO, free: 0))
    }

    func testOutOfSpaceMessageNamesTheFileAndSaysNothingWasDeleted() {
        XCTAssertEqual(Exporter.RanOutWhileAdding(file: "IMG_4690.MOV").localizedDescription,
            "Your iPhone ran out of space while adding IMG_4690.MOV to the zip. That zip was removed; nothing was deleted from your iPhone. Free up some space and try again. Photos you deleted stay in Recently Deleted, still using space, until you empty it.")
    }

    /// A URL keeps the values it has read, and off the main thread nothing
    /// clears them: free space would never change during an export.
    func testFreeSpaceIsReadAgainEachTime() async throws {
        let big = temp.appendingPathComponent("big.bin")
        let (before, after) = try await Task.detached { () -> (Int64, Int64) in
            let before = Exporter.freeBytes()
            FileManager.default.createFile(atPath: big.path, contents: nil)
            let handle = try FileHandle(forWritingTo: big)
            var chunk = Data(count: 10_000_000)
            for _ in 0..<30 {
                chunk.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
                try handle.write(contentsOf: chunk)
            }
            try handle.synchronize()
            try handle.close()
            return (before, Exporter.freeBytes())
        }.value
        XCTAssertGreaterThan(before - after, 150_000_000)
    }

    /// Needs photo access, or it is skipped. In the simulator:
    /// xcrun simctl privacy booted grant photos dev.jey.phonezip
    func testReportedPhotoSizeIsTheSizeOfTheFile() async throws {
        try XCTSkipUnless(PhotoSource.status == .authorized, "no photo access")
        var paths = ZipPathAllocator()
        let photos = PhotoSource.items(photos: true, videos: true, saver: nil, paths: &paths)
        try XCTSkipIf(photos.isEmpty, "no photos")
        for photo in photos.prefix(10) {
            let file = temp.appendingPathComponent(UUID().uuidString)
            try await PhotoSource.write(photo, to: file)
            XCTAssertEqual(PhotoSource.reportedSize(photo.resource), size(of: file), photo.pathInZip)
        }
    }

    // MARK: Batches

    @MainActor
    func testBatchesPauseBetweenZipsAndEveryFileEndsUpInOne() async throws {
        let names = ["a.bin", "b.bin", "c.bin"]
        let folder = try pickedFolder(Dictionary(uniqueKeysWithValues: names.map { ($0, 100_000) }))
        // Room for one file twice, but not for a second one beside it.
        try pretendFreeSpace(250_000)
        let exporter = Exporter()

        exporter.start(photos: false, videos: false, folders: [folder], saver: nil)
        let space = try await wait(for: exporter) { if case .askingSpace(let s) = $0 { s } else { nil } }
        XCTAssertEqual(space.bytes, 300_000)
        XCTAssertEqual(space.free, 250_000)
        // One file per zip here, and the count says so.
        XCTAssertEqual(space.batches, 3)
        exporter.answerSpace(.batches)

        var unzipped: [String: Data] = [:]
        var total: Int64 = 0
        for part in 1...2 {
            let pause = try await waitForPause(exporter, part: part)
            XCTAssertTrue(exporter.batching)
            XCTAssertTrue(exporter.isBusy)
            XCTAssertFalse(pause.zipGone)
            XCTAssertFalse(pause.noRoom)
            XCTAssertEqual(pause.damaged, 0)
            XCTAssertEqual(pause.bytes, size(of: pause.zip))
            total += pause.bytes
            unzipped.merge(try contents(of: pause.zip)) { first, _ in first }

            // With the zip still there, there is no room to go on.
            exporter.continueBatches(deletingZip: false)
            let stuck = try await waitForPause(exporter, part: part)
            XCTAssertTrue(stuck.noRoom)
            XCTAssertTrue(FileManager.default.fileExists(atPath: pause.zip.path))

            if part == 1 {
                exporter.continueBatches(deletingZip: true)
                XCTAssertFalse(FileManager.default.fileExists(atPath: pause.zip.path))
            } else {
                // Moved out in Files instead: noticed on return.
                try FileManager.default.moveItem(at: pause.zip, to: temp.appendingPathComponent("moved.zip"))
                exporter.recheckBatchZip()
                let gone = try await waitForPause(exporter, part: part)
                XCTAssertTrue(gone.zipGone)
                exporter.continueBatches(deletingZip: false)
            }
        }

        let summary = try await wait(for: exporter) { if case .batched(let s) = $0 { s } else { nil } }
        XCTAssertNil(summary.stopped)
        XCTAssertEqual(summary.zips.count, 3)
        XCTAssertEqual([summary.skipped, summary.damaged, summary.notZipped, summary.inICloud], [0, 0, 0, 0])
        XCTAssertNil(summary.report)
        let last = try XCTUnwrap(summary.zips.last)
        XCTAssertEqual(summary.bytes, total + size(of: last))
        unzipped.merge(try contents(of: last)) { first, _ in first }
        XCTAssertEqual(unzipped.count, 3)
        for name in names {
            let original = try Data(contentsOf: folder.url.appendingPathComponent(name))
            XCTAssertEqual(unzipped[name], original, name)
            // The originals are never touched.
            XCTAssertTrue(FileManager.default.fileExists(atPath: folder.url.appendingPathComponent(name).path))
        }
        XCTAssertFalse(exporter.isBusy)
        XCTAssertFalse(exporter.batching)
        XCTAssertNil(exporter.unfinished)
        XCTAssertNil(BatchProgress.load())
    }

    @MainActor
    func testStopHereKeepsThePartsMadeAndListsTheRest() async throws {
        let folder = try pickedFolder(["a.bin": 100_000, "b.bin": 100_000, "c.bin": 100_000])
        try pretendFreeSpace(250_000)
        let exporter = Exporter()
        exporter.start(photos: false, videos: false, folders: [folder], saver: nil)
        _ = try await wait(for: exporter) { if case .askingSpace(let s) = $0 { s } else { nil } }
        exporter.answerSpace(.batches)
        let pause = try await waitForPause(exporter, part: 1)

        exporter.stopBatches()

        let summary = try await wait(for: exporter) { if case .batched(let s) = $0 { s } else { nil } }
        XCTAssertEqual(summary.stopped, "Stopped before everything was zipped.")
        XCTAssertEqual(summary.zips, [pause.zip])
        XCTAssertTrue(FileManager.default.fileExists(atPath: pause.zip.path))
        XCTAssertEqual(summary.notZipped, 2)
        let report = try String(contentsOf: Exporter.documents.appendingPathComponent(try XCTUnwrap(summary.report)),
                                encoding: .utf8)
        XCTAssertTrue(report.contains("Not zipped"))
        XCTAssertEqual(report.components(separatedBy: ".bin").count - 1, 2, report)
    }

    @MainActor
    func testCancellingAtTheWarningMakesNothing() async throws {
        let folder = try pickedFolder(["a.bin": 100_000, "b.bin": 100_000, "c.bin": 100_000])
        try pretendFreeSpace(250_000)
        let before = try documentsNames()
        let exporter = Exporter()
        exporter.start(photos: false, videos: false, folders: [folder], saver: nil)
        _ = try await wait(for: exporter) { if case .askingSpace(let s) = $0 { s } else { nil } }

        exporter.answerSpace(.cancel)

        _ = try await wait(for: exporter) { if case .idle = $0 { true } else { nil } }
        XCTAssertEqual(try documentsNames(), before)
    }

    @MainActor
    func testCopyToDriveInsteadTakesOverFromTheZip() async throws {
        let folder = try pickedFolder(["a.bin": 100_000, "b.bin": 100_000, "c.bin": 100_000])
        let drive = temp.appendingPathComponent("drive")
        try FileManager.default.createDirectory(at: drive, withIntermediateDirectories: true)
        try pretendFreeSpace(250_000)
        let exporter = Exporter()
        exporter.start(photos: false, videos: false, folders: [folder], saver: nil)
        _ = try await wait(for: exporter) { if case .askingSpace(let s) = $0 { s } else { nil } }

        exporter.answerSpace(.drive(PickedFolder(url: drive)))

        let summary = try await wait(for: exporter) { if case .moved(let s) = $0 { s } else { nil } }
        XCTAssertNil(summary.stopped)
        XCTAssertEqual(summary.verified.count, 3)
        XCTAssertTrue(summary.failed.isEmpty, "\(summary.failed)")
        // The zip task that handed over must not come back and change this.
        try await Task.sleep(nanoseconds: 300_000_000)
        guard case .moved = exporter.state else { return XCTFail("\(exporter.state)") }
    }

    @MainActor
    func testAFileThatCannotFitTwiceIsNamed() async throws {
        let folder = try pickedFolder(["huge.bin": 200_000])
        try pretendFreeSpace(250_000)
        let exporter = Exporter()
        exporter.start(photos: false, videos: false, folders: [folder], saver: nil)

        let message = try await wait(for: exporter) { if case .failed(let m) = $0 { m } else { nil } }
        XCTAssertTrue(message.hasPrefix("huge.bin needs about 400 KB free"), message)
    }

    /// Uses PZFakeICloud, which makes some photos act as if they were only in
    /// iCloud. Needs photo access, or it is skipped.
    @MainActor
    func testICloudPhotosAreAskedAboutAfterTheBatchesThenBatchedToo() async throws {
        try XCTSkipUnless(PhotoSource.status == .authorized, "no photo access")
        var paths = ZipPathAllocator()
        let items = PhotoSource.items(photos: true, videos: true, saver: nil, paths: &paths).map(ExportItem.photoResource)
        let largest = Exporter.estimate(items, free: 0).largest
        UserDefaults.standard.set(true, forKey: "PZFakeICloud")
        addTeardownBlock { UserDefaults.standard.removeObject(forKey: "PZFakeICloud") }
        try pretendFreeSpace(largest * 2 + 100_000)
        let exporter = Exporter()
        exporter.start(photos: true, videos: true, folders: [], saver: nil)
        _ = try await wait(for: exporter) { if case .askingSpace(let s) = $0 { s } else { nil } }
        exporter.answerSpace(.batches)

        var zipped = Set<String>()
        var asked = false
        var summary: Exporter.BatchSummary?
        while summary == nil {
            let state = try await wait(for: exporter) { state -> Exporter.State? in
                switch state {
                case .batchReady, .askingICloud, .batched, .failed, .idle: state
                default: nil
                }
            }
            switch state {
            case .batchReady(let pause):
                XCTAssertFalse(pause.noRoom)
                if pause.noRoom { return exporter.cancel() }
                zipped.formUnion(try DriveTransfer.verifyZip(pause.zip) { _, _, _ in })
                exporter.continueBatches(deletingZip: true)
            case .askingICloud:
                asked = true
                exporter.answerICloud(true)
            case .batched(let done):
                summary = done
            default:
                return XCTFail("\(state)")
            }
        }
        try XCTSkipUnless(asked, "PZFakeICloud picked none of these photos")
        let done = try XCTUnwrap(summary)
        zipped.formUnion(try DriveTransfer.verifyZip(try XCTUnwrap(done.zips.last)) { _, _, _ in })
        XCTAssertNil(done.stopped)
        XCTAssertEqual([done.skipped, done.damaged, done.notZipped, done.inICloud], [0, 0, 0, 0])
        XCTAssertEqual(zipped, Set(items.map(\.pathInZip)))
    }

    // MARK: Save Space estimate

    func testShrinkingEstimatesAreSmallerButNeverBiggerThanTheFile() {
        XCTAssertEqual(Shrinker.expectedSize(.photo, of: 1_000_000, seconds: 0), 700_000)
        // A minute of video, however big it is now.
        XCTAssertEqual(Shrinker.expectedSize(.video, of: 400_000_000, seconds: 60), 120_000_000)
        XCTAssertEqual(Shrinker.expectedSize(.video, of: 10_000_000, seconds: 60), 10_000_000)
        // No length known: assume nothing is saved.
        XCTAssertEqual(Shrinker.expectedSize(.video, of: 3_000_000, seconds: 0), 3_000_000)
    }

    /// Needs photo access and a video in the library, or it is skipped.
    func testSaveSpaceEstimateCoversWhatShrinkingReallyMakes() async throws {
        try XCTSkipUnless(PhotoSource.status == .authorized, "no photo access")
        var paths = ZipPathAllocator()
        let videos = PhotoSource.items(photos: false, videos: true, saver: SpaceSaver(keepOriginalVideos: false),
                                       paths: &paths)
        try XCTSkipIf(videos.isEmpty, "no videos")
        for video in videos.prefix(3) {
            let source = temp.appendingPathComponent(UUID().uuidString + ".mov")
            let small = temp.appendingPathComponent(UUID().uuidString + ".mov")
            try await PhotoSource.write(video, to: source)
            XCTAssertEqual(PhotoSource.reportedSize(video.resource), size(of: source))
            try await Shrinker.shrinkVideo(source, to: small, fileType: .mov)
            let sizes = ExportItem.photoResource(video).expectedSizes
            XCTAssertLessThan(sizes.zipped, sizes.source)
            XCTAssertLessThanOrEqual(size(of: small), sizes.zipped,
                                     "\(video.seconds) s, \(sizes.source) bytes before")
        }
    }

    // MARK: Carrying on after the app was closed

    @MainActor
    func testBatchesCarryOnAfterTheAppIsClosedWithoutRepeatingAnything() async throws {
        let names = ["a.bin", "b.bin", "c.bin"]
        let folder = try pickedFolder(Dictionary(uniqueKeysWithValues: names.map { ($0, 100_000) }))
        try pretendFreeSpace(250_000)
        let first = Exporter()
        first.start(photos: false, videos: false, folders: [folder], saver: nil)
        _ = try await wait(for: first) { if case .askingSpace(let s) = $0 { s } else { nil } }
        first.answerSpace(.batches)
        let partOne = try await waitForPause(first, part: 1)
        var unzipped = try contents(of: partOne.zip)
        let progress = try XCTUnwrap(BatchProgress.load())
        XCTAssertEqual(progress.zips, [partOne.zip.lastPathComponent])
        XCTAssertEqual(progress.done.count, 1)

        // A new exporter is what a relaunch makes; the first is left hanging,
        // as if iOS had ended it.
        let second = Exporter()
        XCTAssertNotNil(second.unfinished)
        second.resumeBatches()
        // Part 1 is still here, so it pauses on it again.
        _ = try await waitForPause(second, part: 1)
        second.continueBatches(deletingZip: true)
        let partTwo = try await waitForPause(second, part: 2)
        unzipped.merge(try contents(of: partTwo.zip)) { _, _ in
            XCTFail("a file was zipped twice")
            return Data()
        }
        second.continueBatches(deletingZip: true)

        let summary = try await wait(for: second) { if case .batched(let s) = $0 { s } else { nil } }
        XCTAssertNil(summary.stopped)
        XCTAssertEqual(summary.zips.count, 3)
        XCTAssertEqual(summary.notZipped, 0)
        unzipped.merge(try contents(of: try XCTUnwrap(summary.zips.last))) { _, _ in
            XCTFail("a file was zipped twice")
            return Data()
        }
        XCTAssertEqual(Set(unzipped.keys), Set(names))
        XCTAssertNil(BatchProgress.load())
        XCTAssertNil(second.unfinished)
        // Let the abandoned run end here, so what it writes is cleaned up
        // with this test and not in the middle of the next one.
        first.cancel()
        _ = try await wait(for: first) { if case .batched = $0 { true } else { nil } }
    }

    @MainActor
    func testRelaunchingRemovesAHalfWrittenZipAndNothingElse() throws {
        try pretendFreeSpace(0)
        let finished = Exporter.documents.appendingPathComponent("test part 1.zip")
        let half = Exporter.documents.appendingPathComponent("test part 2.zip")
        for url in [finished, half] { try Data("zip".utf8).write(to: url) }
        BatchProgress(name: "test", photos: false, videos: false, folders: [], limitedPhotoAccess: false,
                      zips: [finished.lastPathComponent], building: half.lastPathComponent).save()

        let exporter = Exporter()

        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.path))
        XCTAssertFalse(FileManager.default.fileExists(atPath: half.path))
        XCTAssertEqual(exporter.unfinished?.zips.count, 1)
        exporter.forgetBatches()
        XCTAssertNil(BatchProgress.load())
        XCTAssertTrue(FileManager.default.fileExists(atPath: finished.path))
    }

    // MARK: What the drive result allows and says

    /// A file that only reached a zip on this iPhone must keep its original:
    /// deleting it would leave nothing off the phone.
    @MainActor
    func testAZipKeptOnThePhoneNeverAllowsDeletingTheOriginal() async throws {
        let source = temp.appendingPathComponent("source"), drive = temp.appendingPathComponent("drive")
        for dir in [source, drive] { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) }
        let zip = temp.appendingPathComponent("kept.zip")
        try writeZip([("failed.txt", Data("failed".utf8))], to: zip)
        var summary = Exporter.DriveSummary(folder: drive)
        for name in ["copied.txt", "failed.txt"] {
            let file = source.appendingPathComponent(name)
            try Data(name.utf8).write(to: file)
            summary.manifest.files[name] = file
        }
        try Data("copied.txt".utf8).write(to: drive.appendingPathComponent("copied.txt"))
        summary.verified = ["copied.txt"]
        summary.failed = ["failed.txt: the copy on the drive didn't match the original"]
        summary.keptInZips = ["failed.txt": zip]
        let exporter = Exporter()

        exporter.deleteOriginals(summary)

        let report = try await wait(for: exporter) { if case .cleaned(let r) = $0 { r } else { nil } }
        XCTAssertEqual(report.filesDeleted, 1)
        XCTAssertFalse(FileManager.default.fileExists(atPath: source.appendingPathComponent("copied.txt").path))
        XCTAssertTrue(FileManager.default.fileExists(atPath: source.appendingPathComponent("failed.txt").path))
    }

    func testTheDriveResultWarnsWheneverSomethingDidNotMakeIt() {
        var summary = Exporter.DriveSummary(folder: temp)
        XCTAssertNil(summary.warning)
        summary.inICloud = 3
        XCTAssertNil(summary.warning)
        summary.failed = ["a: bad copy"]
        XCTAssertEqual(summary.warning, "Finished, but not everything was copied")
        summary.failed = []
        summary.skipped = 1
        XCTAssertEqual(summary.warning, "Finished, but not everything was copied")
        summary.stopped = "The drive was disconnected."
        XCTAssertEqual(summary.warning, "The drive was disconnected.")
    }

    // MARK: Helpers

    private func size(of url: URL) -> Int64 {
        ((try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? NSNumber)?.int64Value ?? -1
    }

    /// A folder of random files (random, so deflate can't shrink them).
    private func pickedFolder(_ files: [String: Int]) throws -> PickedFolder {
        let root = temp.appendingPathComponent("Picked")
        for (name, count) in files {
            let file = root.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            var data = Data(count: count)
            data.withUnsafeMutableBytes { arc4random_buf($0.baseAddress, $0.count) }
            try data.write(to: file)
        }
        return PickedFolder(url: root)
    }

    private func documentsNames() throws -> Set<String> {
        Set(try FileManager.default.contentsOfDirectory(atPath: Exporter.documents.path))
    }

    /// Makes the phone look like it has `spare` bytes beyond the margin (see
    /// PZFreeLimit), and afterwards removes only what the test put in Documents.
    private func pretendFreeSpace(_ spare: Int64) throws {
        let before = try documentsNames()
        let held = before.reduce(Int64(0)) { $0 + max(size(of: Exporter.documents.appendingPathComponent($1)), 0) }
        UserDefaults.standard.set(String(held + spare), forKey: "PZFreeLimit")
        addTeardownBlock {
            UserDefaults.standard.removeObject(forKey: "PZFreeLimit")
            BatchProgress.forget()
            for name in try self.documentsNames().subtracting(before) {
                try FileManager.default.removeItem(at: Exporter.documents.appendingPathComponent(name))
            }
        }
    }

    /// The files in one of our zips, by name, read by unzipping a copy of it.
    private func contents(of zip: URL) throws -> [String: Data] {
        let id = UUID().uuidString
        let copy = temp.appendingPathComponent(id + ".zip"), out = temp.appendingPathComponent(id)
        try FileManager.default.copyItem(at: zip, to: copy)
        try FileManager.default.createDirectory(at: out, withIntermediateDirectories: true)
        let result = try DriveTransfer.copy(zip: copy, into: out) { _, _, _ in }
        XCTAssertTrue(result.failed.isEmpty, "\(result.failed)")
        return try Dictionary(uniqueKeysWithValues: result.verified.map {
            (($0 as NSString).lastPathComponent, try Data(contentsOf: out.appendingPathComponent($0)))
        })
    }

    @MainActor
    private func wait<T>(for exporter: Exporter, _ match: (Exporter.State) -> T?) async throws -> T {
        for _ in 0..<500 {
            if let value = match(exporter.state) { return value }
            try await Task.sleep(nanoseconds: 20_000_000)
        }
        exporter.cancel()
        throw TimedOut(state: "\(exporter.state)")
    }

    private struct TimedOut: Error { let state: String }

    @MainActor
    private func waitForPause(_ exporter: Exporter, part: Int) async throws -> Exporter.BatchPause {
        try await wait(for: exporter) { if case .batchReady(let p) = $0, p.part == part { p } else { nil } }
    }

    /// A solid-color image with the given number of frames.
    private func writeImage(frames: Int, type: UTType, to url: URL) throws {
        let out = try XCTUnwrap(CGImageDestinationCreateWithURL(url as CFURL, type.identifier as CFString, frames, nil))
        for frame in 0..<frames {
            let context = try XCTUnwrap(CGContext(data: nil, width: 64, height: 64, bitsPerComponent: 8, bytesPerRow: 0,
                                                  space: CGColorSpaceCreateDeviceRGB(),
                                                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(red: CGFloat(frame) / 3, green: 0.4, blue: 0.8, alpha: 1)
            context.fill(CGRect(x: 0, y: 0, width: 64, height: 64))
            CGImageDestinationAddImage(out, try XCTUnwrap(context.makeImage()), nil)
        }
        XCTAssertTrue(CGImageDestinationFinalize(out))
    }

    /// Writes a plain (stored) zip by hand, so a byte of one file can be
    /// flipped afterwards: the checksum in the zip then no longer matches.
    private func writeZip(_ files: [(path: String, data: Data)], to url: URL, damaging damaged: String? = nil) throws {
        func le<T: FixedWidthInteger>(_ value: T) -> Data { withUnsafeBytes(of: value.littleEndian) { Data($0) } }
        var zip = Data(), directory = Data()
        var flip: Int?
        for file in files {
            let name = Data(file.path.utf8)
            let crc = file.data.withUnsafeBytes { UInt32(crc32(0, $0.bindMemory(to: UInt8.self).baseAddress, uInt($0.count))) }
            let size = UInt32(file.data.count)
            // version, flags (UTF-8 names), stored, time, date, crc, sizes, name length, extra length
            let fields = le(UInt16(20)) + le(UInt16(0x0800)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0x5821))
                + le(crc) + le(size) + le(size) + le(UInt16(name.count)) + le(UInt16(0))
            let offset = UInt32(zip.count)
            zip += le(UInt32(0x04034b50)) + fields + name
            if file.path == damaged { flip = zip.count }
            zip += file.data
            directory += le(UInt32(0x02014b50)) + le(UInt16(20)) + fields
                + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt32(0)) + le(offset) + name
        }
        let start = UInt32(zip.count)
        zip += directory
        zip += le(UInt32(0x06054b50)) + le(UInt16(0)) + le(UInt16(0)) + le(UInt16(files.count)) + le(UInt16(files.count))
            + le(UInt32(directory.count)) + le(start) + le(UInt16(0))
        if let flip { zip[flip] ^= 0xFF }
        try zip.write(to: url)
    }
}
