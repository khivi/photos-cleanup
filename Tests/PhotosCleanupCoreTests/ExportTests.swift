import Foundation
import Testing

@testable import PhotosCleanupCore

let utc = TimeZone(identifier: "UTC")!

@Test func exporterCopiesOnlyNewOrChangedAndNeverDeletes() async throws {
    let lib = FakeLibrary([Photo(uuid: "a", date: t0), Photo(uuid: "b", date: t0), Photo(uuid: "c")])
    lib.names.withLock { $0 = ["a": "IMG_0001", "b": "img_0001", "c": "IMG_0002"] }
    let dest = tempDir()
    let ex = Exporter(library: lib, destination: dest, timeZone: utc)
    try await ex.refresh()
    #expect(await ex.status.pending == 3)

    await ex.run()
    #expect(Set(lib.exported.withLock { $0 }) == ["a", "b", "c"])
    let files = try FileManager.default.subpathsOfDirectory(atPath: dest.path).sorted()
    #expect(files.contains("2024/01/IMG_0001.jpg"))
    #expect(files.contains("2024/01/img_0001 (1).jpg"))
    #expect(files.contains("undated/IMG_0002.jpg"))
    var s = await ex.status
    #expect((s.exported, s.pending, s.done, s.total, s.running) == (3, 0, 3, 3, false))
    #expect(s.lastExport != nil)

    // A rerun from a fresh launch: reads the manifest, copies only the edited photo, to the same file.
    lib.exported.withLock { $0 = [] }
    lib.modified.withLock { $0 = ["b": 5] }
    let again = Exporter(library: lib, destination: dest, timeZone: utc)
    await again.run()
    #expect(lib.exported.withLock { $0 } == ["b"])
    #expect(try Data(contentsOf: dest.appending(path: "2024/01/img_0001 (1).jpg")) == Data("b".utf8))

    // A photo gone from the library keeps its files; one that fails is retried next run.
    let fewer = FakeLibrary([Photo(uuid: "a", date: t0), Photo(uuid: "d", date: t0)])
    fewer.exportFails.withLock { $0 = ["d"] }
    let third = Exporter(library: fewer, destination: dest, timeZone: utc)
    await third.run()
    s = await third.status
    #expect(s.failed.keys.sorted() == ["2024/01/d"])
    #expect(s.pending == 1)
    #expect(FileManager.default.fileExists(atPath: dest.appending(path: "undated/IMG_0002.jpg").path))
    fewer.exportFails.withLock { $0 = [] }
    await third.run()
    #expect(fewer.exported.withLock { $0 } == ["d"])
    #expect(await third.status.failed.isEmpty)
}

@Test func exporterCopiesSeveralAtOnce() async throws {
    let lib = FakeLibrary((0..<12).map { Photo(uuid: "p\($0)", date: t0) })
    lib.names.withLock { $0 = Dictionary(uniqueKeysWithValues: (0..<12).map { ("p\($0)", "IMG") }) }
    let dest = tempDir()
    let ex = Exporter(library: lib, destination: dest, timeZone: utc)
    await ex.run()
    let peak = lib.inFlight.withLock { $0.max }
    #expect(peak > 1 && peak <= 4)
    #expect(lib.exported.withLock { $0 }.sorted() == (0..<12).map { "p\($0)" }.sorted())
    let s = await ex.status
    #expect((s.exported, s.done, s.total, s.failed.count) == (12, 12, 12, 0))
    let files = try FileManager.default.subpathsOfDirectory(atPath: dest.path).filter { $0.hasSuffix(".jpg") }
    #expect(Set(files).count == 12)
}

@Test func exporterWithoutDestinationOrDiskDoesNothing() async throws {
    let lib = FakeLibrary([Photo(uuid: "a", date: t0)])
    let none = Exporter(library: lib)
    try await none.refresh()
    await none.run()
    #expect(await none.status.pending == 0)
    #expect(await none.missing(["a"]) == 0)

    let unplugged = Exporter(library: lib, destination: URL(filePath: "/Volumes/pc-test-missing-\(UUID())"))
    try await unplugged.refresh()
    await unplugged.run()
    let s = await unplugged.status
    #expect((s.connected, s.pending) == (false, 1))
    #expect(lib.exported.withLock { $0 }.isEmpty)
}

@MainActor @Test func exportSidebarLabels() async throws {
    let photos = [
        Photo(uuid: "a", date: t0),
        Photo(uuid: "b", date: t0),
        Photo(uuid: "c", date: t0),
    ]
    let (cleanup, lib) = try await makeCleanup(photos)
    let dest = tempDir()
    let ex = Exporter(library: lib, timeZone: utc)
    let model = ReviewModel(cleanup: cleanup, exporter: ex, dir: tempDir())
    await model.select(.export)
    #expect(model.exportCountsLabel == "No destination")
    #expect(!model.canExport)

    await model.setExportDestination(dest)
    #expect(model.exportCountsLabel == "0 in export · 3 to copy")
    #expect(model.exportLastLabel() == "Never exported")
    #expect(model.canExport)

    await ex.run()
    await model.pollExport()  // what the screen's poll does
    await model.select(.export)
    #expect(model.exportCountsLabel == "3 in export · 0 to copy")
}

@MainActor @Test func chosenExportDestinationIsSavedAndReplaced() async throws {
    let (cleanup, lib) = try await makeCleanup([])
    let defaults = freshDefaults()
    let model = ReviewModel(
        cleanup: cleanup, exporter: Exporter(library: lib, timeZone: utc), dir: tempDir(), defaults: defaults)
    let first = tempDir()
    let second = tempDir()

    await model.chooseExportDestination(first)
    await model.chooseExportDestination(second)
    #expect(loadExportDestination(defaults: defaults)?.url.canonical == second.canonical)
    #expect(model.export.destination?.canonical == second.canonical)
}

@Test func manifestDropsStemsThatLeaveTheExport() {
    let m = ExportManifest(tsv: "a\t1\t../victim/keep\nb\t1\t/abs/x\nc\t1\t2024/01/ok\n")
    #expect(m.entries.keys.sorted() == ["c"])
}

@Test func manifestKeepsOnlyStemsOfTheExportsShape() {
    let rows = [
        "a/b", "2024/05/x/y", "foo/05/x", "2024/5/x", "2024/05/..", "2024/05/IMG", "undated/IMG", "undated/x/y",
    ]
    let m = ExportManifest(tsv: rows.enumerated().map { "\($0)\t1\t\($1)\n" }.joined())
    #expect(m.entries.values.map(\.stem).sorted() == ["2024/05/IMG", "undated/IMG"])
}

@Test func fileNamesCannotBreakTheManifest() {
    var m = ExportManifest()
    let stem = m.stem(for: "a", dir: "2024/05", name: "a\tb\nc\rd")
    #expect(stem == "2024/05/a_b_c_d")
    m.record(id: "a", modified: 1, stem: stem)
    #expect(ExportManifest(tsv: m.tsv).entries["a"]?.stem == stem)
}

@Test func fileNamesStayOneComponent() {
    var m = ExportManifest()
    for (id, name) in [("x", "../../escape"), ("y", "a/b"), ("z", "..")] {
        let stem = m.stem(for: id, dir: "2024/01", name: name)
        #expect(stem.hasPrefix("2024/01/"))
        let rest = stem.dropFirst("2024/01/".count)
        #expect(!rest.contains("/") && rest != ".." && rest != ".")
    }
}

@Test func exporterIgnoresAPlantedStemOutsideTheExport() async throws {
    let root = tempDir()
    let dest = root.appending(path: "dest")
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    try "a\t1\t../victim/keep\n".write(
        to: dest.appending(path: Exporter.manifestName), atomically: true, encoding: .utf8)
    let victim = root.appending(path: "victim/keep.jpg")
    try FileManager.default.createDirectory(at: victim.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("mine".utf8).write(to: victim)
    let lib = FakeLibrary([Photo(uuid: "a", date: t0)])
    lib.modified.withLock { $0 = ["a": 5] }

    await Exporter(library: lib, destination: dest, timeZone: utc).run()
    #expect(try Data(contentsOf: victim) == Data("mine".utf8))
    #expect(try Data(contentsOf: dest.appending(path: "2024/01/a.jpg")) == Data("a".utf8))
}

@Test func exporterNeverReplacesAFileItDidNotWrite() async throws {
    let dest = tempDir()
    let mine = dest.appending(path: "2024/01/IMG_0001.jpg")
    try FileManager.default.createDirectory(at: mine.deletingLastPathComponent(), withIntermediateDirectories: true)
    try Data("mine".utf8).write(to: mine)
    let lib = FakeLibrary([Photo(uuid: "a", date: t0)])
    lib.names.withLock { $0 = ["a": "IMG_0001"] }

    let ex = Exporter(library: lib, destination: dest, timeZone: utc)
    await ex.run()
    #expect(try Data(contentsOf: mine) == Data("mine".utf8))
    #expect(try Data(contentsOf: dest.appending(path: "2024/01/IMG_0001 (1).jpg")) == Data("a".utf8))

    lib.modified.withLock { $0 = ["a": 9] }  // an edit in Photos re-exports into its own file
    await ex.run()
    #expect(try Data(contentsOf: mine) == Data("mine".utf8))
    #expect(!FileManager.default.fileExists(atPath: dest.appending(path: "2024/01/IMG_0001 (2).jpg").path))
}

@Test func exporterRefusesAMonthFolderThatIsASymlink() async throws {
    let root = tempDir()
    let dest = root.appending(path: "dest")
    let elsewhere = root.appending(path: "elsewhere")
    try FileManager.default.createDirectory(at: dest.appending(path: "2024"), withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: elsewhere, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: dest.appending(path: "2024/01"), withDestinationURL: elsewhere)
    let lib = FakeLibrary([Photo(uuid: "a", date: t0)])

    let ex = Exporter(library: lib, destination: dest, timeZone: utc)
    await ex.run()
    #expect(try FileManager.default.contentsOfDirectory(atPath: elsewhere.path).isEmpty)
    #expect(await ex.status.failed["2024/01/a"] == "a folder on its path is a symbolic link")
}

@Test func exporterRefusesAManifestStemInASymlinkedFolder() async throws {
    let root = tempDir()
    let dest = root.appending(path: "dest")
    let victim = root.appending(path: "victim")
    try FileManager.default.createDirectory(at: dest, withIntermediateDirectories: true)
    try FileManager.default.createDirectory(at: victim, withIntermediateDirectories: true)
    try FileManager.default.createSymbolicLink(at: dest.appending(path: "2023"), withDestinationURL: victim)
    try Data("a\t12345\t2023/01/keep\n".utf8).write(to: dest.appending(path: Exporter.manifestName))
    let lib = FakeLibrary([Photo(uuid: "a", date: t0)])

    let ex = Exporter(library: lib, destination: dest, timeZone: utc)
    await ex.run()
    #expect(try FileManager.default.contentsOfDirectory(atPath: victim.path).isEmpty)
    #expect(await ex.status.failed["2023/01/keep"] == "a folder on its path is a symbolic link")
}

@Test func stemsNeverShareAFileWithAnotherPhotosEdit() {
    var m = ExportManifest()
    #expect(m.stem(for: "a", dir: "2024/01", name: "IMG_0001") == "2024/01/IMG_0001")
    #expect(m.stem(for: "b", dir: "2024/01", name: "IMG_0001_edited") == "2024/01/IMG_0001_edited (1)")
    #expect(m.stem(for: "c", dir: "2024/02", name: "IMG_0002_edited") == "2024/02/IMG_0002_edited")
    #expect(m.stem(for: "d", dir: "2024/02", name: "IMG_0002") == "2024/02/IMG_0002 (1)")
    var read = ExportManifest(tsv: "a\t1\t2024/01/IMG_0001\n")
    #expect(read.stem(for: "b", dir: "2024/01", name: "img_0001_EDITED") == "2024/01/img_0001_EDITED (1)")
}

@Test func stemsCollideAcrossUnicodeNormalization() {
    var m = ExportManifest()
    #expect(m.stem(for: "a", dir: "2024/01", name: "Jos\u{e9}") == "2024/01/Jos\u{e9}")
    #expect(m.stem(for: "b", dir: "2024/01", name: "Jose\u{301}") == "2024/01/Jose\u{301} (1)")
}

@Test func exporterReexportsFilesDeletedFromTheExport() async throws {
    let lib = FakeLibrary([Photo(uuid: "a", date: t0), Photo(uuid: "b", date: t0)])
    let dest = tempDir()
    let ex = Exporter(library: lib, destination: dest, timeZone: utc)
    await ex.run()
    let file = dest.appending(path: "2024/01/a.jpg")
    try FileManager.default.removeItem(at: file)
    #expect(FileManager.default.fileExists(atPath: dest.appending(path: Exporter.manifestName).path))
    #expect(await ex.missing(["a", "b"]) == 1)

    lib.exported.withLock { $0 = [] }
    let fresh = Exporter(library: lib, destination: dest, timeZone: utc)
    #expect(await fresh.missing(["a", "b"]) == 1)
    try await fresh.refresh()
    #expect(await fresh.status.pending == 1)
    await fresh.run()
    #expect(lib.exported.withLock { $0 } == ["a"])
    #expect(try Data(contentsOf: file) == Data("a".utf8))
    #expect(await fresh.missing(["a", "b"]) == 0)
    #expect(await fresh.status.pending == 0)

    try FileManager.default.removeItem(at: file)
    lib.exported.withLock { $0 = [] }
    await ex.run()
    #expect(lib.exported.withLock { $0 } == ["a"])
}
