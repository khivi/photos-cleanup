import Foundation
import ImageIO
import Testing
import UniformTypeIdentifiers

@testable import PhotosCleanupCore

private func row(_ status: ImportStatus, _ rel: String, match: String? = nil) -> ImportRow {
    let url = URL(filePath: "/root/" + rel)
    let ext = url.pathExtension.lowercased()
    return ImportRow(
        status: status, rel: rel, match: match, detail: nil,
        stem: url.deletingPathExtension().path.lowercased(), isImage: ["jpg", "heic"].contains(ext),
        isMovie: ext == "mov")
}

private func moves(_ rows: [ImportRow], skip: [String] = []) -> [String: String] {
    Dictionary(uniqueKeysWithValues: ImportScan.plan(rows, skip: skip).map { ($0.from, $0.to) })
}

@Test func importPlanSortsIntoDoneAndImport() {
    let m = moves(
        [
            row(.inLibrary, "2012/a.jpg", match: "A"),
            row(.liveVideo, "2012/a.mov"),  // goes with its still
            row(.other, "2012/aO.aae"),  // an edit's sidecar, too
            row(.new, "2012/b.jpg"),
            row(.liveVideo, "2012/Live Videos/b.mov"),  // next to its still, where Photos pairs them
            row(.copy, "copies/a.jpg", match: "2012/a.jpg"),  // its original is in the library: done
            row(.copy, "copies/b.jpg", match: "2012/b.jpg"),  // its original isn't yet: stays put
            row(.newCheckDate, "2012/c.jpg"),
            row(.newUndated, "2012/d.jpg"),
            row(.unreadable, "2012/e.jpg"),  // neither: stays
            row(.new, "Not in Photos/f.jpg"),  // already waiting
            row(.inLibrary, "Not in Photos/g.jpg", match: "G"),  // imported since
            row(.newUndated, "Check date/j.jpg"),  // waiting beside Not in Photos/: stays
            row(.removed, "Already in Photos/r.jpg", match: "R"),  // its photo merged or deleted since
            row(.liveVideo, "Already in Photos/r.mov"),  // goes with it
            row(.removed, "Removed/s.jpg"),  // stays
            row(.copy, "Already in Photos/t.jpg", match: "Removed/s.jpg"),  // a removed photo's copy follows it
            row(.inLibraryByName, "Check date/k.jpg", match: "K"),  // imported and its date fixed
            row(.new, "Already in Photos/h.jpg"),  // deleted from the library since
            row(.skipped, "Export/i.jpg"),
        ], skip: ["Export"])
    #expect(
        m == [
            "2012/a.jpg": "Already in Photos/2012/a.jpg", "2012/a.mov": "Already in Photos/2012/a.mov",
            "2012/aO.aae": "Already in Photos/2012/aO.aae",
            "2012/b.jpg": "Not in Photos/2012/b.jpg", "2012/Live Videos/b.mov": "Not in Photos/2012/b.mov",
            "copies/a.jpg": "Already in Photos/copies/a.jpg",
            "2012/c.jpg": "Check date/2012/c.jpg", "2012/d.jpg": "Check date/2012/d.jpg",
            "Not in Photos/g.jpg": "Already in Photos/g.jpg", "Already in Photos/h.jpg": "Not in Photos/h.jpg",
            "Check date/k.jpg": "Already in Photos/k.jpg",
            "Already in Photos/r.jpg": "Removed/r.jpg", "Already in Photos/r.mov": "Removed/r.mov",
            "Already in Photos/t.jpg": "Removed/t.jpg",
        ])
}

@Test func importPlanMovesALibraryPackageOnlyWhole() {
    let lib = "Old.photoslibrary/originals/"
    #expect(
        moves([row(.inLibrary, lib + "a.jpg", match: "A"), row(.libraryCache, "Old.photoslibrary/resources/x")])
            == ["Old.photoslibrary": "Already in Photos/Old.photoslibrary"])
    #expect(moves([row(.inLibrary, lib + "a.jpg", match: "A"), row(.new, lib + "b.jpg")]).isEmpty)
}

/// A JPEG of `w`×`h` with an EXIF capture time ("2024:01:01 10:00:00"), or none.
private func jpeg(_ url: URL, _ w: Int, _ h: Int, taken: String?, gray: CGFloat = 0.5) throws {
    try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
    let ctx = CGContext(
        data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(),
        bitmapInfo: 0)!
    ctx.setFillColor(gray: gray, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
    let dest = CGImageDestinationCreateWithURL(url as CFURL, UTType.jpeg.identifier as CFString, 1, nil)!
    let props: [CFString: Any] =
        taken.map { [kCGImagePropertyExifDictionary: [kCGImagePropertyExifDateTimeOriginal: $0]] } ?? [:]
    CGImageDestinationAddImage(dest, ctx.makeImage()!, props as CFDictionary)
    #expect(CGImageDestinationFinalize(dest))
}

@Test func importScanMatchesFilesAndSortsTheFolder() async throws {
    let taken = exifFormatter("yyyy:MM:dd HH:mm:ss").date(from: "2024:01:01 10:00:00")!
    let lib = FakeLibrary([Photo(uuid: "A", date: taken)])
    lib.sizes.withLock { $0 = ["A": (64, 48)] }
    let root = tempDir()
    try jpeg(root.appending(path: "2024/IMG_1.jpg"), 64, 48, taken: "2024:01:01 10:00:00")  // in the library
    try FileManager.default.createDirectory(at: root.appending(path: "backup"), withIntermediateDirectories: true)
    try FileManager.default.copyItem(
        at: root.appending(path: "2024/IMG_1.jpg"), to: root.appending(path: "backup/IMG_1.jpg"))  // a copy
    try jpeg(root.appending(path: "2024/IMG_2.jpg"), 64, 48, taken: "2024:01:01 11:00:00", gray: 0.2)  // new
    try jpeg(root.appending(path: "2024/scan.jpg"), 32, 32, taken: nil)  // no camera date
    try Data("notes".utf8).write(to: root.appending(path: "2024/notes.txt"))

    let scan = try await Importer(library: lib).scan(root)
    let status = Dictionary(uniqueKeysWithValues: scan.rows.map { ($0.rel, $0.status) })
    #expect(status["2024/IMG_1.jpg"] == .inLibrary)
    #expect(status["backup/IMG_1.jpg"] == .copy)
    #expect(status["2024/IMG_2.jpg"] == .new)
    #expect(status["2024/scan.jpg"] == .newUndated)
    #expect(status["2024/notes.txt"] == .other)
    #expect(scan.rows.first { $0.rel == "2024/IMG_1.jpg" }?.match == "A")
    #expect((scan.toDone, scan.toImport) == (2, 2))

    #expect(scan.apply().isEmpty)
    let fm = FileManager.default
    for p in [
        "Already in Photos/2024/IMG_1.jpg", "Already in Photos/backup/IMG_1.jpg", "Not in Photos/2024/IMG_2.jpg",
        "Check date/2024/scan.jpg",
    ] {
        #expect(fm.fileExists(atPath: root.appending(path: p).path), "\(p)")
    }
    #expect(fm.fileExists(atPath: root.appending(path: "2024/notes.txt").path))  // not a photo: stays
    #expect(!fm.fileExists(atPath: root.appending(path: "backup").path))  // emptied, dropped

    // A rerun after importing: Not in Photos/ moves to Already in Photos/. A Delete Me photo counts as removed from the
    // library: its files (and copies) go to Removed/, not back to Not in Photos/.
    let later = FakeLibrary([
        Photo(uuid: "A", date: taken, albums: ["All - Delete Me"]),
        Photo(uuid: "B", date: taken + 3600),
    ])
    later.sizes.withLock { $0 = ["A": (64, 48), "B": (64, 48)] }
    let again = try await Importer(library: later).scan(root)
    let to = Dictionary(uniqueKeysWithValues: again.moves.map { ($0.from, $0.to) })
    #expect(to["Not in Photos/2024/IMG_2.jpg"] == "Already in Photos/2024/IMG_2.jpg")
    #expect(to["Already in Photos/2024/IMG_1.jpg"] == "Removed/2024/IMG_1.jpg")
    #expect(to["Already in Photos/backup/IMG_1.jpg"] == "Removed/backup/IMG_1.jpg")
    #expect((again.fromDone, again.toRemoved) == (0, 2))
}

@MainActor @Test func importIsOffOnceEverythingIsInPhotos() async throws {
    let taken = exifFormatter("yyyy:MM:dd HH:mm:ss").date(from: "2024:01:01 10:00:00")!
    let lib = FakeLibrary([Photo(uuid: "A", date: taken)])
    lib.sizes.withLock { $0 = ["A": (64, 48)] }
    let root = tempDir()
    try jpeg(root.appending(path: "a.jpg"), 64, 48, taken: "2024:01:01 10:00:00")
    let (cleanup, _) = try await makeCleanup([], library: lib)
    let m = ReviewModel(cleanup: cleanup, importer: Importer(library: lib), dir: tempDir(), defaults: freshDefaults())
    await m.addImportFolder(root)
    #expect(m.canImport)  // a.jpg still to move to Already in Photos
    await m.sortImportFolder()
    #expect(!m.canImport)
}

@MainActor @Test func importScreenChecksSortsAndRemembersFolders() async throws {
    let taken = exifFormatter("yyyy:MM:dd HH:mm:ss").date(from: "2024:01:01 10:00:00")!
    let lib = FakeLibrary([Photo(uuid: "A", date: taken)])
    lib.sizes.withLock { $0 = ["A": (64, 48)] }
    let root = tempDir()
    try jpeg(root.appending(path: "a.jpg"), 64, 48, taken: "2024:01:01 10:00:00")
    try jpeg(root.appending(path: "b.jpg"), 64, 48, taken: "2024:01:01 11:00:00", gray: 0.2)
    try jpeg(root.appending(path: "Export/c.jpg"), 64, 48, taken: "2024:01:01 12:00:00", gray: 0.8)
    let (cleanup, _) = try await makeCleanup([], library: lib)
    let settings = tempDir()
    let defaults = freshDefaults()
    let m = ReviewModel(cleanup: cleanup, importer: Importer(library: lib), dir: settings, defaults: defaults)
    await m.select(.importFolders)
    #expect(m.importStatusCounts.isEmpty && m.windowSubtitle.isEmpty && !m.canImport)

    await m.addImportFolder(root)
    #expect(m.importScan?.newCount == 2 && m.importScan?.moves.count == 3)
    #expect(m.importStatusCounts.map(\.status) == ["In Photos", "Not in Photos"])
    #expect(m.importStatusCounts.map(\.count) == [1, 2])
    #expect(
        m.importSortPreview
            == "2 not in Photos: to the Not in Photos folder\n1 already in Photos: to the Already in Photos folder")
    #expect(loadImportFolders(defaults: defaults).map(\.url.canonical) == [root.canonical])

    await m.sortImportFolder()
    #expect(m.status == "Moved 3 of 3 files.")
    #expect(m.importInbox?.lastPathComponent == "Not in Photos")
    #expect(m.importScan?.newCount == 2 && m.importScan?.moves.isEmpty == true && m.canImport)
    #expect(!m.canSortImport)

    #expect(m.deleteKeyLabel == "Remove from List" && m.canDeleteKey)
    m.deleteKey()  // ⌫ removes the folder from the list; the folder stays on disk
    #expect(FileManager.default.fileExists(atPath: root.path))
    #expect(m.importFolder == nil && !m.canDeleteKey && loadImportFolders(defaults: defaults).isEmpty)
}

@Test func importMatchesHoldWhenFilesMove() async throws {
    // Two frames of one second, same size: each is its own library photo, by name, wherever it sits.
    let taken = exifFormatter("yyyy:MM:dd HH:mm:ss").date(from: "2024:01:01 10:00:00")!
    let lib = FakeLibrary([Photo(uuid: "A", date: taken), Photo(uuid: "B", date: taken)])
    lib.sizes.withLock { $0 = ["A": (64, 48), "B": (64, 48)] }
    lib.files.withLock { $0 = ["A": ["img_2.jpg"], "B": ["img_1.jpg"]] }
    let root = tempDir()
    try jpeg(root.appending(path: "trip/IMG_1.jpg"), 64, 48, taken: "2024:01:01 10:00:00")
    try jpeg(root.appending(path: "trip/IMG_2.jpg"), 64, 48, taken: "2024:01:01 10:00:00", gray: 0.2)
    let first = try await Importer(library: lib).scan(root)
    let match = Dictionary(uniqueKeysWithValues: first.rows.map { ($0.rel, $0.match) })
    #expect(match["trip/IMG_1.jpg"] == "B" && match["trip/IMG_2.jpg"] == "A")
    #expect(first.apply().isEmpty)

    let again = try await Importer(library: lib).scan(root)
    #expect(again.moves.isEmpty)
    let moved = Dictionary(uniqueKeysWithValues: again.rows.map { ($0.rel, $0.match) })
    #expect(moved["Already in Photos/trip/IMG_1.jpg"] == "B" && moved["Already in Photos/trip/IMG_2.jpg"] == "A")
}

@Test func importManifestRecordsWhatDoneStandsFor() {
    let rows = [
        row(.inLibrary, "2012/a.jpg", match: "A"),
        row(.liveVideo, "2012/a.mov"),  // follows its still: no row of its own
        row(.copy, "copies/a.jpg", match: "2012/a.jpg"),  // its original's photo
        row(.new, "2012/b.jpg"),
        row(.inLibrary, "Not in Photos/g.jpg", match: "G"),
        row(.new, "Already in Photos/h.jpg"),  // leaving it
        row(.inLibrary, "Old.photoslibrary/originals/p.jpg", match: "P"),  // its package moves whole
    ]
    #expect(
        ImportScan.manifest(rows, moves: ImportScan.plan(rows, skip: [])) == [
            "2012/a.jpg": "A", "copies/a.jpg": "A", "g.jpg": "G", "Old.photoslibrary/originals/p.jpg": "P",
        ])
}

@Test func importDecisionsHoldUntilTheirPhotoLeavesTheLibrary() async throws {
    let taken = exifFormatter("yyyy:MM:dd HH:mm:ss").date(from: "2024:01:01 10:00:00")!
    let lib = FakeLibrary([Photo(uuid: "A", date: taken), Photo(uuid: "B", date: taken)])
    lib.sizes.withLock { $0 = ["A": (64, 48), "B": (64, 48)] }
    lib.files.withLock { $0 = ["A": ["img_2.jpg"], "B": ["img_1.jpg"]] }
    let root = tempDir()
    try jpeg(root.appending(path: "trip/IMG_1.jpg"), 64, 48, taken: "2024:01:01 10:00:00")
    try jpeg(root.appending(path: "trip/IMG_2.jpg"), 64, 48, taken: "2024:01:01 10:00:00", gray: 0.2)
    #expect(try await Importer(library: lib).scan(root).apply().isEmpty)
    let manifest = root.appending(path: "Already in Photos/manifest.tsv")
    #expect(try String(contentsOf: manifest, encoding: .utf8) == "trip/IMG_1.jpg\tB\ntrip/IMG_2.jpg\tA\n")

    // Names that would now pair the frames the other way: the recorded decisions stand.
    lib.files.withLock { $0 = ["A": ["img_1.jpg"], "B": ["img_2.jpg"]] }
    let again = try await Importer(library: lib).scan(root)
    #expect(again.moves.isEmpty)
    let match = Dictionary(uniqueKeysWithValues: again.rows.map { ($0.rel, $0.match) })
    #expect(match["Already in Photos/trip/IMG_1.jpg"] == "B" && match["Already in Photos/trip/IMG_2.jpg"] == "A")

    // B deleted from the library: its file goes to Removed/ for good, and its row goes.
    let later = FakeLibrary([Photo(uuid: "A", date: taken)])
    later.sizes.withLock { $0 = ["A": (64, 48)] }
    later.files.withLock { $0 = ["A": ["img_2.jpg"]] }
    let after = try await Importer(library: later).scan(root)
    #expect(after.moves == [ImportMove(from: "Already in Photos/trip/IMG_1.jpg", to: "Removed/trip/IMG_1.jpg")])
    #expect(after.apply().isEmpty)
    #expect(try String(contentsOf: manifest, encoding: .utf8) == "trip/IMG_2.jpg\tA\n")
    let settled = try await Importer(library: later).scan(root)
    #expect(settled.moves.isEmpty)
    #expect(settled.rows.first { $0.rel == "Removed/trip/IMG_1.jpg" }?.status == .removed)

    // A byte copy of it left in Already in Photos/ follows it, rather than going back to Not in Photos/.
    try FileManager.default.createDirectory(
        at: root.appending(path: "Already in Photos/again"), withIntermediateDirectories: true)
    try FileManager.default.copyItem(
        at: root.appending(path: "Removed/trip/IMG_1.jpg"),
        to: root.appending(path: "Already in Photos/again/IMG_1.jpg"))
    #expect(
        try await Importer(library: later).scan(root).moves == [
            ImportMove(from: "Already in Photos/again/IMG_1.jpg", to: "Removed/again/IMG_1.jpg")
        ])
}

@Test func importMovesAnOldDoneFolderWithItsDecisions() async throws {
    let taken = exifFormatter("yyyy:MM:dd HH:mm:ss").date(from: "2024:01:01 10:00:00")!
    let lib = FakeLibrary([Photo(uuid: "A", date: taken), Photo(uuid: "B", date: taken)])
    lib.sizes.withLock { $0 = ["A": (64, 48), "B": (64, 48)] }
    lib.files.withLock { $0 = ["A": ["img_2.jpg"], "B": ["img_1.jpg"]] }
    let root = tempDir()
    let fm = FileManager.default
    try jpeg(root.appending(path: "Done/trip/IMG_1.jpg"), 64, 48, taken: "2024:01:01 10:00:00")
    try jpeg(root.appending(path: "Done/trip/IMG_2.jpg"), 64, 48, taken: "2024:01:01 10:00:00", gray: 0.2)
    // Recorded the other way round from what the names now say: the decisions move with the files.
    let recorded = "trip/IMG_1.jpg\tA\ntrip/IMG_2.jpg\tB\n"
    try recorded.write(to: root.appending(path: "Done/manifest.tsv"), atomically: true, encoding: .utf8)

    let scan = try await Importer(library: lib).scan(root)
    #expect(
        scan.moves
            == ["IMG_1.jpg", "IMG_2.jpg"].map {
                ImportMove(from: "Done/trip/" + $0, to: "Already in Photos/trip/" + $0)
            })
    #expect(scan.apply().isEmpty)
    #expect(!fm.fileExists(atPath: root.appending(path: "Done").path))
    let manifest = root.appending(path: ImportScan.manifestPath)
    #expect(try String(contentsOf: manifest, encoding: .utf8) == recorded)
    #expect(try await Importer(library: lib).scan(root).moves.isEmpty)
}

@Test func importMovesAnOldImportFolderToNotInPhotos() async throws {
    let root = tempDir()
    try jpeg(root.appending(path: "Import/trip/a.jpg"), 64, 48, taken: "2024:01:01 11:00:00")
    let scan = try await Importer(library: FakeLibrary([])).scan(root)
    #expect(scan.moves == [ImportMove(from: "Import/trip/a.jpg", to: "Not in Photos/trip/a.jpg")])
    #expect(scan.apply().isEmpty)
    #expect(!FileManager.default.fileExists(atPath: root.appending(path: "Import").path))
    #expect(try await Importer(library: FakeLibrary([])).scan(root).moves.isEmpty)
}

@Test func importTakesEveryReencodeOfAPhotoButNotABurstSiblings() async throws {
    let taken = exifFormatter("yyyy:MM:dd HH:mm:ss").date(from: "2024:01:01 10:00:00")!
    let root = tempDir()
    // An export holding one photo three times, re-encoded: same size, time and picture, other bytes.
    for (i, g) in [0.5, 0.51, 0.52].enumerated() {
        try jpeg(root.appending(path: "export/us - \(i).jpg"), 64, 48, taken: "2024:01:01 10:00:00", gray: g)
    }
    // Burst frames named for the camera: the library holds IMG_1, so IMG_2 is not it, however alike.
    try jpeg(root.appending(path: "trip/IMG_1.jpg"), 64, 48, taken: "2024:01:01 10:00:05", gray: 0.2)
    try jpeg(root.appending(path: "trip/IMG_2.jpg"), 64, 48, taken: "2024:01:01 10:00:05", gray: 0.21)
    func key(_ rel: String) -> [UInt8] {
        pictureKey(CGImageSourceCreateWithURL(root.appending(path: rel) as CFURL, nil))!
    }
    let lib = FakeLibrary([Photo(uuid: "A", date: taken), Photo(uuid: "B", date: taken + 5)])
    lib.sizes.withLock { $0 = ["A": (64, 48), "B": (64, 48)] }
    lib.files.withLock { $0 = ["A": ["bf7c91cc.jpeg"], "B": ["img_1.jpg"]] }
    lib.keys.withLock { $0 = ["A": key("export/us - 0.jpg"), "B": key("trip/IMG_1.jpg")] }

    let scan = try await Importer(library: lib).scan(root)
    let status = Dictionary(uniqueKeysWithValues: scan.rows.map { ($0.rel, ($0.status, $0.match)) })
    for i in 0..<3 { #expect(status["export/us - \(i).jpg"]! == (.inLibrary, "A"), "us - \(i)") }
    #expect(status["trip/IMG_1.jpg"]! == (.inLibrary, "B"))
    #expect(status["trip/IMG_2.jpg"]!.0 == .new)
}

@Test func importTakesASmallerVersionOfAMergedPhoto() async throws {
    // Merge Duplicates kept the library's 128x96 version; the folder has the 64x48 one.
    let taken = exifFormatter("yyyy:MM:dd HH:mm:ss").date(from: "2024:01:01 10:00:00")!
    let root = tempDir()
    try jpeg(root.appending(path: "old/IMG_1.jpg"), 64, 48, taken: "2024:01:01 10:00:00")
    try jpeg(root.appending(path: "old/crop.jpg"), 48, 48, taken: "2024:01:01 10:00:00")  // another shape
    let big = root.appending(path: "big.jpg")
    try jpeg(big, 128, 96, taken: nil)
    let lib = FakeLibrary([Photo(uuid: "A", date: taken)])
    lib.sizes.withLock { $0 = ["A": (128, 96)] }
    lib.keys.withLock { $0 = ["A": pictureKey(CGImageSourceCreateWithURL(big as CFURL, nil))!] }
    try FileManager.default.removeItem(at: big)

    let status = Dictionary(
        uniqueKeysWithValues: try await Importer(library: lib).scan(root).rows.map { ($0.rel, ($0.status, $0.match)) })
    #expect(status["old/IMG_1.jpg"]! == (.inLibrary, "A"))
    #expect(status["old/crop.jpg"]!.0 == .new)
}

private func rootAndOutside() throws -> (URL, URL) {
    let base = tempDir()
    let (root, outside) = (base.appending(path: "root"), base.appending(path: "outside"))
    for d in [root, outside] { try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true) }
    return (root, outside)
}

private func contents(_ dir: URL) -> [String] {
    (try? FileManager.default.contentsOfDirectory(atPath: dir.path)) ?? []
}

@Test func importNeverMovesThroughASymlinkedImportFolder() async throws {
    let (root, outside) = try rootAndOutside()
    try jpeg(root.appending(path: "x.jpg"), 64, 48, taken: "2024:01:01 11:00:00")
    try Data("sidecar".utf8).write(to: root.appending(path: "x.plist"))
    try FileManager.default.createSymbolicLink(at: root.appending(path: "Not in Photos"), withDestinationURL: outside)

    let scan = try await Importer(library: FakeLibrary([])).scan(root)
    #expect(Set(scan.moves.map(\.from)) == ["x.jpg", "x.plist"])
    let failed = scan.apply()
    #expect(contents(outside).isEmpty)
    #expect(Set(failed.keys) == ["x.jpg", "x.plist"])
    for f in ["x.jpg", "x.plist"] { #expect(FileManager.default.fileExists(atPath: root.appending(path: f).path)) }
}

@Test func importNeverMovesFromAFolderSwappedForASymlinkAfterTheScan() async throws {
    let (root, outside) = try rootAndOutside()
    try jpeg(root.appending(path: "sub/a.jpg"), 64, 48, taken: "2024:01:01 11:00:00")
    let scan = try await Importer(library: FakeLibrary([])).scan(root)
    #expect(scan.moves.map(\.to) == ["Not in Photos/sub/a.jpg"])

    let fm = FileManager.default
    try fm.removeItem(at: root.appending(path: "sub"))
    try jpeg(outside.appending(path: "a.jpg"), 32, 32, taken: nil)
    try fm.createSymbolicLink(at: root.appending(path: "sub"), withDestinationURL: outside)
    let failed = scan.apply()
    #expect(failed.keys.contains("sub/a.jpg"))
    #expect(contents(outside) == ["a.jpg"])
    #expect(!fm.fileExists(atPath: root.appending(path: "Not in Photos/sub/a.jpg").path))
}

@Test func importNeverWritesTheManifestThroughASymlinkedDoneFolder() async throws {
    let taken = exifFormatter("yyyy:MM:dd HH:mm:ss").date(from: "2024:01:01 10:00:00")!
    let lib = FakeLibrary([Photo(uuid: "A", date: taken)])
    lib.sizes.withLock { $0 = ["A": (64, 48)] }
    let (root, outside) = try rootAndOutside()
    try jpeg(root.appending(path: "IMG_1.jpg"), 64, 48, taken: "2024:01:01 10:00:00")
    try FileManager.default.createSymbolicLink(
        at: root.appending(path: "Already in Photos"), withDestinationURL: outside)

    let scan = try await Importer(library: lib).scan(root)
    #expect(!scan.manifest.isEmpty)
    #expect(scan.apply().keys.contains(ImportScan.manifestPath))
    #expect(contents(outside).isEmpty)
}

@Test func importRemovesEmptiedFoldersWithoutDeletingWhatIsLeftInThem() async throws {
    let root = tempDir()
    let fm = FileManager.default
    try jpeg(root.appending(path: "a/x.jpg"), 64, 48, taken: "2024:01:01 11:00:00")
    try Data().write(to: root.appending(path: "a/.DS_Store"))
    try jpeg(root.appending(path: "b/y.jpg"), 32, 32, taken: "2025:06:01 12:00:00", gray: 0.2)
    try fm.createDirectory(at: root.appending(path: "b/.DS_Store"), withIntermediateDirectories: true)
    try Data("mine".utf8).write(to: root.appending(path: "b/.DS_Store/keep.txt"))

    #expect(try await Importer(library: FakeLibrary([])).scan(root).apply().isEmpty)
    #expect(!fm.fileExists(atPath: root.appending(path: "a").path))
    #expect(fm.fileExists(atPath: root.appending(path: "Not in Photos/b/y.jpg").path))
    #expect(fm.fileExists(atPath: root.appending(path: "b/.DS_Store/keep.txt").path))
}
