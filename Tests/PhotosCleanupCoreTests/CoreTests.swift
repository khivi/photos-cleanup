import Foundation
import Testing

@testable import PhotosCleanupCore

// MARK: Pure rules

@Test func candidateFilter() {
    let year = { (y: Int) in ISO8601DateFormatter().date(from: "\(y)-01-01T00:00:00Z") }
    let photos = [
        Photo(uuid: "plain", date: year(2024)),
        Photo(uuid: "shot", date: year(2024), screenshot: true),
        Photo(uuid: "movie", date: year(2024), isMovie: true),
        Photo(uuid: "fav", date: year(2024), favorite: true),
        Photo(uuid: "mine", date: year(2024), albums: ["Trip to Goa"]),  // the user's own album protects it
        Photo(uuid: "named", date: year(2024), albums: ["Screenshots"]),  // whatever the album's name
        Photo(uuid: "filed", date: year(2024), albums: ["Screenshots - Delete Me"]),  // nor a review album
        Photo(uuid: "undated"),
        Photo(uuid: "old", date: year(1990)),
    ]
    let ignore = loadIgnoreAlbums(dir: tempDir())
    #expect(candidatePhotos(photos, ignoring: ignore).map(\.uuid) == ["plain", "filed", "undated", "old"])
    #expect(candidatePhotos(photos, ignoring: ignore, kind: .screenshot).map(\.uuid) == ["shot"])
    #expect(
        candidatePhotos(photos, ignoring: ignore, requireValidDate: true).map(\.uuid) == ["plain", "filed"])
}

@Test func ignoreFilesAddAlbums() throws {
    let dir = tempDir()
    try "# a comment\nFamily\n\n".write(
        to: dir.appendingPathComponent("albums_ignore"), atomically: true, encoding: .utf8)
    try "Work\n".write(to: dir.appendingPathComponent("albums_ignore.local"), atomically: true, encoding: .utf8)
    let ignore = loadIgnoreAlbums(dir: dir)
    #expect(ignore.isSuperset(of: ["Family", "Work", "Screenshots - Delete Me"]))
    #expect(!ignore.contains("# a comment") && !ignore.contains("Screenshots"))
}

@Test func ignoreAlbumsRoundTrip() throws {
    let dir = tempDir()
    try "# mine\nFamily\n".write(to: dir.appendingPathComponent("albums_ignore"), atomically: true, encoding: .utf8)
    #expect(userIgnoreAlbums(dir: dir) == ["Family"])
    try saveIgnoreAlbums(["Work", "Trips"], dir: dir)
    #expect(userIgnoreAlbums(dir: dir) == ["Work", "Trips"])
    #expect(try String(contentsOf: dir.appendingPathComponent("albums_ignore"), encoding: .utf8).hasPrefix("# mine\n"))
    #expect(loadIgnoreAlbums(dir: dir).isSuperset(of: ["Work", "Trips"]))
    #expect(!loadIgnoreAlbums(dir: dir).contains("Family"))
}

@Test func keepAlbumPhotosToggle() async throws {
    let photos = [
        Photo(uuid: "plain"), Photo(uuid: "mine", albums: ["Trip to Goa"]),
        Photo(uuid: "fav", favorite: true, albums: ["Trip to Goa"]),
        Photo(uuid: "filed", albums: ["Trip to Goa", "Paperwork - Delete Me"]),
        Photo(uuid: "kept", albums: ["Trip to Goa", Passes.keepAlbum]),
    ]
    let ignore = loadIgnoreAlbums(dir: tempDir())
    #expect(candidatePhotos(photos, ignoring: ignore).map(\.uuid) == ["plain"])
    #expect(
        candidatePhotos(photos, ignoring: ignore, keepAlbumPhotos: false).map(\.uuid) == [
            "plain", "mine", "filed", "kept",
        ])
    let (on, _) = try await makeCleanup(photos)
    #expect(Set(try await on.candidates("paperwork").map(\.uuid)) == ["plain"])
    let (off, _) = try await makeCleanup(photos, keepAlbumPhotos: false)
    #expect(Set(try await off.candidates("paperwork").map(\.uuid)) == ["plain", "mine"])
}

@Test func onlyTheChosenAlbumsKeepPhotosSafe() async throws {
    let photos = [
        Photo(uuid: "plain"), Photo(uuid: "trip", albums: ["Trip to Goa"]),
        Photo(uuid: "wedding", albums: ["Trip to Goa", "Wedding"]), Photo(uuid: "kept", albums: [Passes.keepAlbum]),
    ]
    let ignore = loadIgnoreAlbums(dir: tempDir())
    #expect(
        candidatePhotos(photos, ignoring: ignore, keepAlbumPhotos: false, safeAlbums: ["Wedding"]).map(\.uuid) == [
            "plain", "trip", "kept",
        ])
    let c = Cleanup(
        library: FakeLibrary(photos), judge: FakeJudge(), cacheDir: tempDir(), ignoreAlbums: ignore,
        keepAlbumPhotos: false, safeAlbums: ["Wedding"])
    try await c.load()
    #expect(Set(try await c.candidates("paperwork").map(\.uuid)) == ["plain", "trip"])  // kept is always safe

    let dir = tempDir()
    try saveIgnoreAlbums(["Wedding"], dir: dir, file: safeAlbumsFile)
    #expect(userIgnoreAlbums(dir: dir, file: safeAlbumsFile) == ["Wedding"] && userIgnoreAlbums(dir: dir).isEmpty)
}

@MainActor @Test func everyPassHasOneName() {
    for (key, title) in Passes.all {
        #expect(Passes.waitingAlbum(in: ["\(title) - Delete Me"]) == "\(title) - Delete Me")
        #expect(Passes.about[key]?.isEmpty == false, "\(key) needs a tooltip")
        #expect(Passes.captions[key]?.isEmpty == false, "\(key) needs a caption")
    }
    // The app's tabs read exactly the pass titles.
    for (key, title) in Passes.all {
        #expect(ReviewModel.tabs.contains { $0.view == .pass(key) && $0.title == title })
    }
}

@Test func paperworkNeverPreselectsAMisreadScreenshotForDelete() {
    let shot = Verdict(keep: false, kind: "screenshot", reason: "A hand with a ring")
    #expect(passVerdict("paperwork", shot)?.keep == true)
    #expect(passVerdict("screenshots", shot)?.keep == false)  // the Screenshots pass is untouched
    #expect(passVerdict("paperwork", Verdict(keep: false, kind: "receipt", reason: ""))?.keep == false)
}

@Test func pendingDropsLinesForUnknownPasses() throws {
    let dir = tempDir()
    try "bursts\ta\tdelete\nall\tb\tkeep\nbogus\tc\tdelete\nBursts\td\tdelete\n".write(
        to: dir.appendingPathComponent("pending"), atomically: true, encoding: .utf8)
    #expect(Set(loadPending(dir: dir).keys) == ["a", "b"])
}

@Test func cachedVerdictsDeleteOnlyKindsTheModelIsTrustedOn() async throws {
    let verdicts = [
        "doc": Verdict(keep: false, kind: "document", reason: ""),
        "odd": Verdict(keep: false, kind: "bogus", reason: ""),
        "receipt": Verdict(keep: false, kind: "receipt", reason: ""),
    ]
    let (c, _) = try await makeCleanup([], verdicts: verdicts)
    #expect(await c.verdicts.mapValues(\.keep) == ["doc": true, "odd": true, "receipt": false])
}

// MARK: Passes over a Cleanup

@Test func screenshotsAttachVerdicts() async throws {
    let v = Verdict(keep: false, kind: "receipt", reason: "Paid coffee receipt")
    let photos = [Photo(uuid: "a", screenshot: true), Photo(uuid: "b", screenshot: true)]
    let (c, _) = try await makeCleanup(photos, verdicts: ["a": v], judge: FakeJudge(off: "off"))
    let r = try await c.pass("screenshots")
    #expect(r.photos.map(\.photo.uuid).sorted() == ["a", "b"])
    #expect(r.photos.first { $0.photo.uuid == "a" }?.verdict == v)
}

@Test func paperworkShowsOnlyVisionUtilityPhotosTheModelKeptAsUtility() async throws {
    let receipt = Verdict(keep: false, kind: "receipt", reason: "Paid")
    let picture = Verdict(keep: true, kind: "picture", reason: "Not a utility image")
    // c: not judged yet; d: Vision says not utility.
    let (c, _) = try await makeCleanup(
        "abcd".map { Photo(uuid: String($0)) },
        vision: ["a": vr(utility: true), "b": vr(utility: true), "c": vr(utility: true), "d": vr()],
        verdicts: ["a": receipt, "b": picture], judge: FakeJudge(off: "off"))
    let r = try await c.pass("paperwork")
    #expect(r.photos.map(\.photo.uuid) == ["a"])
    #expect(r.photos[0].verdict == receipt)
}

@Test func burstsGroupWithBestAndNewestFirst() async throws {
    var photos = dated(["a": 0, "b": 10, "c": 20, "far": 500, "d": 1000, "e": 1010, "f": 1020])
    photos.append(Photo(uuid: "filed", date: t0.addingTimeInterval(1020), albums: [Passes.keepAlbum]))
    let scores: [String: Double] = ["a": 0.1, "b": 0.9, "c": 0.5, "far": 0.5, "d": 0.2, "e": 0.3, "f": 0.8]
    let (c, _) = try await makeCleanup(photos, vision: scores.mapValues { vr($0) })
    let r = try await c.pass("bursts")
    #expect(r.groups.map { [$0.best] + $0.photos.map(\.uuid) } == [["f", "d", "e", "f"], ["b", "a", "b", "c"]])
}

@Test func burstsSplitWhereShotsLookDifferent() async throws {
    // One burst: two repeats of a shot, two of another, a one-off (e), two utility images
    // (f, g: document pages look alike to prints) and one not analysed (h).
    let photos = dated(["a": 0, "b": 10, "c": 20, "d": 30, "e": 40, "f": 50, "g": 60, "h": 70])
    let vision: [String: VisionResult?] = [
        "a": vr(0.5, [0]), "b": vr(0.5, [0.1]), "c": vr(0.5, [2]), "d": vr(0.5, [2.1]), "e": vr(0.5, [5]),
        "f": vr(0.5, utility: true, [9]), "g": vr(0.5, utility: true, [9]),
    ]
    let (c, _) = try await makeCleanup(photos, vision: vision)
    #expect(try await c.pass("bursts").groups.map { $0.photos.map(\.uuid) } == [["c", "d"], ["a", "b"]])
}

/// Photos at hours past local midnight of t0's day, so day boundaries hold in any time zone.
private func atHours(_ hours: KeyValuePairs<String, Double>) -> [Photo] {
    let midnight = Calendar.current.startOfDay(for: t0)
    return hours.map { Photo(uuid: $0.key, date: midnight.addingTimeInterval($0.value * 3600)) }
}

@Test func similarGroupsByDayAgainstTheFirstPhoto() async throws {
    // a, b, c: same day, c is 0.4 from a but 0.8 from nothing else; d: 0.5 from a, so a new
    // group even though only 0.1 from c (no chaining); e: two days later, never joins a.
    let photos = atHours(["a": 1, "b": 3, "c": 5, "d": 7, "e": 49, "f": 9, "u": 2])
    let vision: [String: VisionResult?] = [
        "a": vr(0.1, [0]), "b": vr(0.9, [0.2]), "c": vr(0.5, [0.4]), "d": vr(0.5, [0.5]),
        "e": vr(0.5, [0]), "f": vr(0.5, [3]), "u": vr(0.5, utility: true, [0]),
    ]
    let (c, _) = try await makeCleanup(photos, vision: vision)
    let r = try await c.pass("similar")
    #expect(r.groups.map { $0.photos.map(\.uuid) } == [["a", "b", "c"]])
    #expect(r.groups[0].best == "b")
}

@Test func groupsRecomputeWhenAMoveOrAVisionResultChangesThem() async throws {
    let photos = atHours(["a": 1, "b": 3, "c": 5])
    // a and b analysed in an earlier run; c's analysis is held until the gate opens.
    let lib = FakeLibrary(photos, vision: ["a": vr(0.5, [0]), "b": vr(0.5, [0]), "c": vr(0.5, [0])])
    lib.gate.close()
    let (c, _) = try await makeCleanup(
        photos, vision: ["a": vr(0.5, [0]), "b": vr(0.5, [0])], library: lib)
    func similar() async throws -> [[String]] { try await c.pass("similar").groups.map { $0.photos.map(\.uuid) } }
    #expect(try await similar() == [["a", "b"]])
    #expect(try await similar() == [["a", "b"]])  // unchanged: the cached groups
    _ = try await c.apply(delete: ["b": "similar"], keep: [:])
    #expect(try await similar().isEmpty)  // a alone is no group
    lib.gate.open()
    await settle(c)
    #expect(try await similar() == [["a", "c"]])
}

@Test func similarLeavesOutBurstMembers() async throws {
    // a, b are a burst (10 s apart); c, d are hours later and look the same as them.
    let midnight = Calendar.current.startOfDay(for: t0)
    let photos = [("a", 3600.0), ("b", 3610), ("c", 7200), ("d", 10800)].map {
        Photo(uuid: $0.0, date: midnight.addingTimeInterval($0.1))
    }
    let vision: [String: VisionResult?] = ["a": vr(0.5, [0]), "b": vr(0.5, [0]), "c": vr(0.5, [0]), "d": vr(0.5, [0])]
    let (c, _) = try await makeCleanup(photos, vision: vision)
    #expect(try await c.pass("bursts").groups.map { $0.photos.map(\.uuid) } == [["a", "b"]])
    #expect(try await c.pass("similar").groups.map { $0.photos.map(\.uuid) } == [["c", "d"]])
}

@Test func lowQualityFiltersByVisionScore() async throws {
    let vision: [String: VisionResult?] = ["a": vr(-0.9), "b": vr(0.5), "edge": vr(Passes.lowQualityMax), "c": nil]
    let (c, _) = try await makeCleanup(["a", "b", "c", "edge"].map { Photo(uuid: $0) }, vision: vision)
    #expect(Set(try await c.pass("low-quality").photos.map(\.photo.uuid)) == ["a", "edge"])
    #expect(Set(try await c.pass("low-quality", threshold: 0.6).photos.map(\.photo.uuid)) == ["a", "b", "edge"])
}

@Test func passesSkipPhotosAlreadyFiled() async throws {
    let photos = [
        Photo(uuid: "a", screenshot: true),
        Photo(uuid: "b", screenshot: true, albums: ["Screenshots - Delete Me"]),
        Photo(uuid: "c", screenshot: true, albums: [Passes.keepAlbum]),
        Photo(uuid: "d", screenshot: true, albums: ["Low Quality - Delete Me"]),  // another pass's album
    ]
    let (c, _) = try await makeCleanup(photos, judge: FakeJudge(off: "off"), keepAlbumPhotos: false)
    #expect(Set(try await c.pass("screenshots").photos.map(\.photo.uuid)) == ["a"])
}

@Test func unknownPassThrows() async throws {
    let (c, _) = try await makeCleanup([])
    await #expect(throws: CleanupError.unknownPass) { try await c.pass("bogus") }
}

@Test func countsOnlyWhereKnown() async throws {
    let photos = dated(["a": 0, "b": 1, "c": 2])
    let dir = tempDir()
    let judge = FakeJudge(off: "off")
    var (c, lib) = try await makeCleanup(photos, judge: judge, cacheDir: dir)
    lib.gate.close()  // hold the Vision job so its results don't land yet
    var counts = await c.counts()
    #expect(counts["all"] == nil && counts["screenshots"] == 0)
    #expect(counts["low-quality"] == .some(nil) && counts["bursts"] == .some(nil) && counts["paperwork"] == .some(nil))
    lib.gate.open()
    await settle(c)

    let pic = Verdict(keep: true, kind: "picture", reason: "")
    let doc = Verdict(keep: false, kind: "receipt", reason: "")
    let vision: [String: VisionResult?] = ["a": vr(-0.9, utility: true, [0]), "b": vr(0.5, [0.1]), "c": vr(0.5, [0.2])]
    (c, lib) = try await makeCleanup(
        photos, vision: vision, verdicts: ["a": doc, "b": pic, "c": pic], judge: judge, cacheDir: tempDir())
    counts = await c.counts()
    #expect(counts["paperwork"] == 1 && counts["bursts"] == 2 && counts["low-quality"] == 1)
}

@Test func paperworkIsCountedWithoutOpeningItsPass() async throws {
    let photos = [Photo(uuid: "a"), Photo(uuid: "b"), Photo(uuid: "odd")]
    let vision: [String: VisionResult?] = [
        "a": vr(0.5, utility: true, [0]), "b": vr(0.5, utility: true, [0.1]), "odd": vr(0.5, utility: true, [0.2]),
    ]
    let judge = FakeJudge([  // "odd" gets no verdict: unjudgeable, like the pass leaves it out
        "a": Verdict(keep: false, kind: "receipt", reason: ""), "b": Verdict(keep: true, kind: "picture", reason: ""),
    ])
    judge.gate.close()
    let (c, _) = try await makeCleanup(photos, vision: vision, judge: judge)
    #expect(await c.counts()["paperwork"] == .some(nil))  // queued for verdicts, not yet judged
    judge.gate.open()
    await settle(c)
    #expect(await c.counts()["paperwork"] == 1 && Set(judge.judged.withLock { $0 }) == ["a", "b", "odd"])

    let (off, _) = try await makeCleanup(photos, vision: vision, judge: FakeJudge(off: "off"))
    #expect(await off.counts()["paperwork"] == 0)  // no verdicts on this Mac: the pass shows none
}

@Test func refusedPhotosAreCachedAndFailedOnesRetriedAfterRestart() async throws {
    let photos = [Photo(uuid: "r"), Photo(uuid: "f")]
    let vision: [String: VisionResult?] = ["r": vr(0.5, utility: true, [0]), "f": vr(0.5, utility: true, [0.1])]
    let dir = tempDir()
    let first = FakeJudge(refuse: ["r"])
    let (c, _) = try await makeCleanup(photos, vision: vision, judge: first, cacheDir: dir)
    _ = await c.counts()
    await settle(c)
    #expect(Set(first.judged.withLock { $0 }) == ["r", "f"])

    let again = FakeJudge()
    let (restarted, _) = try await makeCleanup(photos, vision: vision, judge: again, cacheDir: dir)
    _ = await restarted.counts()
    await settle(restarted)
    #expect(again.judged.withLock { $0 } == ["f"])  // "r" stays refused; "f" may pass this time
    #expect(await restarted.counts()["paperwork"] == 0)
}

#if canImport(FoundationModels, _version: 2.0)
    import FoundationModels

    @Test func onlyARefusalIsUnjudgeable() throws {
        guard #available(macOS 27.0, *) else { return }
        let ctx = LanguageModelSession.GenerationError.Context(debugDescription: "")
        #expect(Model.judged(LanguageModelSession.GenerationError.guardrailViolation(ctx)) == .unjudgeable)
        #expect(Model.judged(LanguageModelSession.GenerationError.rateLimited(ctx)) == .failed)
        #expect(Model.judged(LanguageModelSession.GenerationError.assetsUnavailable(ctx)) == .failed)
        #expect(Model.judged(CancellationError()) == .failed)
    }
#endif

// MARK: Background jobs

@Test func visionJobAnalysesCachesAndReportsProgress() async throws {
    let dir = tempDir()
    let lib = FakeLibrary([Photo(uuid: "a"), Photo(uuid: "b")], vision: ["a": vr(-0.9)])
    let (c, _) = try await makeCleanup([], library: lib, cacheDir: dir)
    lib.gate.close()
    #expect(await c.startVision(lib.all) == JobProgress(pending: 2, total: 2))
    #expect(await c.startVision([lib.all[0]]).pending == 2)  // in progress: not queued twice
    lib.gate.open()
    await settle(c)
    #expect(lib.visionCalls.withLock { $0 } == [["a", "b"]])
    let vision = await c.vision
    #expect(vision["a"]??.score == -0.9)
    #expect(vision["b"] == .some(nil))  // no local image: recorded, not retried
    // A restart reads the disk cache: nothing analysed again.
    let restarted = Cleanup(library: lib, judge: FakeJudge(), cacheDir: dir, ignoreAlbums: [])
    try await restarted.load()
    #expect(await restarted.startVision(lib.all).pending == 0)
}

@Test func secondPassQueuesBehindARunningClassifier() async throws {
    let shots = [Photo(uuid: "s1"), Photo(uuid: "s2")]
    let judge = FakeJudge([
        "s1": Verdict(keep: true, kind: "notes", reason: ""),
        "s2": Verdict(keep: true, kind: "notes", reason: ""),
        "u1": Verdict(keep: true, kind: "notes", reason: ""),
    ])
    let (c, _) = try await makeCleanup([], judge: judge)
    judge.gate.close()
    await c.startClassifier(shots)  // Screenshots tab
    await c.startClassifier([Photo(uuid: "u1")])  // Paperwork tab, mid-run
    await c.startClassifier(shots)  // Screenshots reopened: already in flight, not re-queued
    #expect(await c.classify == JobProgress(pending: 3, total: 3, verdicts: true))
    judge.gate.open()
    await settle(c)
    #expect(judge.judged.withLock { $0 } == ["s1", "s2", "u1"])
    await c.startClassifier([Photo(uuid: "u2")])  // a new run starts from idle
    #expect(await c.classify.total == 1)
}

@Test func photosTheModelCantJudgeAreNotRequeuedEveryPoll() async throws {
    let judge = FakeJudge()  // judges nothing: every answer is nil
    let (c, _) = try await makeCleanup([], judge: judge)
    await c.startClassifier([Photo(uuid: "x")])
    await settle(c)
    await c.startClassifier([Photo(uuid: "x")])  // the UI's next poll
    #expect(await c.classify.pending == 0)
    #expect(judge.judged.withLock { $0 } == ["x"])
}

@Test func verdictsOffReportedWithoutJudging() async throws {
    let judge = FakeJudge(off: "needs macOS 27")
    let (c, _) = try await makeCleanup([], judge: judge)
    await c.startClassifier([Photo(uuid: "a")])
    #expect(await c.classify == JobProgress(error: "needs macOS 27"))
    #expect(judge.judged.withLock { $0 }.isEmpty)
}

// MARK: Commit and decisions

@Test func applyDeletesRemovesAndKeepsTheRestInOneAlbum() async throws {
    let photos = "abc".map { Photo(uuid: String($0), screenshot: true) }
    let (c, lib) = try await makeCleanup(photos, judge: FakeJudge(off: "off"), keepAlbumPhotos: false)
    let done = try await c.apply(delete: ["a": "screenshots"], keep: ["b": "screenshots"])
    #expect(done == .init(deleted: ["a"], kept: ["b"]))
    #expect(lib.deletes.withLock { $0 } == [["a"]])
    #expect(lib.adds.withLock { $0.map { "\($0.album):\($0.uuids)" } } == ["Photos Cleanup - Keep:[\"b\"]"])
    #expect(try await c.pass("screenshots").photos.map(\.photo.uuid) == ["c"])
    #expect(await c.photos.map(\.uuid).sorted() == ["b", "c"])
}

@Test func aCancelledApplyChangesNothing() async throws {
    let photos = "ab".map { Photo(uuid: String($0), screenshot: true) }
    let (c, lib) = try await makeCleanup(photos, judge: FakeJudge(off: "off"), keepAlbumPhotos: false)
    lib.cancelsDelete.withLock { $0 = true }
    #expect(try await c.apply(delete: ["a": "screenshots"], keep: ["b": "screenshots"]) == nil)
    #expect(lib.adds.withLock { $0 }.isEmpty)
    #expect(try await c.pass("screenshots").photos.map(\.photo.uuid).sorted() == ["a", "b"])
}

@Test func applyNeverDeletesAPhotoAFavoriteOrAnAlbumProtects() async throws {
    let photos = [
        Photo(uuid: "a"), Photo(uuid: "fav", favorite: true), Photo(uuid: "mine", albums: ["Trip to Goa"]),
        Photo(uuid: "kept", albums: [Passes.keepAlbum]), Photo(uuid: "wedding", albums: ["Wedding"]),
    ]
    let all = Dictionary(uniqueKeysWithValues: photos.map { ($0.uuid, "bursts") })
    let (c, lib) = try await makeCleanup(photos)
    #expect(try await c.apply(delete: all, keep: [:])?.deleted == ["a"])
    #expect(lib.deletes.withLock { $0 } == [["a"]])

    let some = FakeLibrary(photos)
    let off = Cleanup(
        library: some, judge: FakeJudge(), cacheDir: tempDir(), ignoreAlbums: loadIgnoreAlbums(dir: tempDir()),
        keepAlbumPhotos: false, safeAlbums: ["Wedding"])
    try await off.load()
    #expect(Set(try await off.apply(delete: all, keep: [:])?.deleted ?? []) == ["a", "mine"])
    #expect(some.deletes.withLock { $0.map(Set.init) } == [["a", "mine"]])
}

@Test func applySkipsPhotosNoLongerInTheLibrary() async throws {
    let (c, lib) = try await makeCleanup([Photo(uuid: "a")])
    #expect(try await c.apply(delete: ["x": "bursts"], keep: ["y": "bursts"]) == .init(deleted: [], kept: []))
    #expect(lib.deletes.withLock { $0 }.isEmpty && lib.adds.withLock { $0 }.isEmpty)
    let denied = FakeLibrary([Photo(uuid: "a")], status: "denied")
    let (d, _) = try await makeCleanup([], library: denied)
    await #expect(throws: LibraryError.accessDenied) { try await d.apply(delete: ["a": "bursts"], keep: [:]) }
}

/// Each row as "kind uuid decision verdict_keep", with "-" for a missing field.
private func decisionRows(_ dir: URL) -> Set<String> {
    Set(
        readJSONLines(dir.appendingPathComponent(Cleanup.decisionsLog)).map { r in
            ["kind", "uuid", "decision", "verdict_keep"].map { r[$0].map { "\($0)" } ?? "-" }.joined(separator: " ")
        })
}

@Test func applyLogsEveryDecisionWithTheVerdictsItsPassShowed() async throws {
    let verdicts = [
        "a": Verdict(keep: false, kind: "receipt", reason: ""),  // user deletes: agree
        "b": Verdict(keep: false, kind: "ticket", reason: ""),  // user keeps: override
        "d": Verdict(keep: false, kind: "receipt", reason: ""),  // Low Quality never shows a verdict
    ]
    let dir = tempDir()
    let (c, _) = try await makeCleanup(
        "abcd".map { Photo(uuid: String($0)) }, verdicts: verdicts, judge: FakeJudge(off: "off"), cacheDir: dir)
    _ = try await c.apply(
        delete: ["a": "screenshots", "c": "screenshots", "d": "low-quality"], keep: ["b": "screenshots"])
    #expect(
        decisionRows(dir) == [
            "screenshots a delete 0", "screenshots b keep 0", "screenshots c delete -", "low-quality d delete -",
        ])
}

@Test func deleteLogsEachDeleteMePhotoAndACancelLogsNothing() async throws {
    let photos = [
        Photo(uuid: "s", albums: ["Screenshots - Delete Me"]), Photo(uuid: "l", albums: ["Bursts - Delete Me"]),
        Photo(uuid: "n"),
    ]
    let dir = tempDir()
    let (c, lib) = try await makeCleanup(photos, judge: FakeJudge(off: "off"), cacheDir: dir)
    lib.leftWaiting.withLock { $0 = ["l"] }  // moved out of Delete Me in Photos: never deleted, never logged
    lib.cancelsDelete.withLock { $0 = true }
    #expect(try await c.delete(["s", "l", "n"]).deleted.isEmpty)
    #expect(decisionRows(dir).isEmpty)
    lib.cancelsDelete.withLock { $0 = false }
    #expect(try await c.delete(["s", "n"]).deleted == ["s"])
    #expect(decisionRows(dir) == ["- s delete -"])
}

@Test func theDecisionsLogMovesOutOfTheCacheFolder() async throws {
    let (cache, logs) = (tempDir(), tempDir())
    let old = cache.appendingPathComponent(Cleanup.decisionsLog)
    try "{\"uuid\":\"old\"}\n".write(to: old, atomically: true, encoding: .utf8)
    let c = Cleanup(
        library: FakeLibrary([Photo(uuid: "a")]), judge: FakeJudge(off: "off"), cacheDir: cache, ignoreAlbums: [],
        logDir: logs)
    #expect(!FileManager.default.fileExists(atPath: old.path))
    try await c.load()
    _ = try await c.apply(delete: [:], keep: ["a": "bursts"])
    #expect(
        readJSONLines(logs.appendingPathComponent(Cleanup.decisionsLog)).map { $0["uuid"] as? String } == ["old", "a"])

    try "{\"uuid\":\"older\"}\n".write(to: old, atomically: true, encoding: .utf8)
    _ = Cleanup(library: FakeLibrary([]), judge: FakeJudge(), cacheDir: cache, ignoreAlbums: [], logDir: logs)
    #expect(readJSONLines(logs.appendingPathComponent(Cleanup.decisionsLog)).count == 3)
    #expect(!FileManager.default.fileExists(atPath: old.path))
}

@Test func footprintCountsMemoryInUse() throws {
    let before = try #require(footprintMB())
    let block = [UInt8](repeating: 1, count: 64 << 20)  // written, so resident
    let after = try #require(footprintMB())
    withExtendedLifetime(block) {
        #expect(after.now - before.now >= 48)
        #expect(after.peak >= after.now)
    }
}

@Test func visionCacheRoundTrips() {
    let line = Cleanup.visionLine("u", vr(-0.25, utility: true, [0.5, -1]))
    let url = tempDir().appendingPathComponent("v.jsonl")
    try? (line + "\n" + Cleanup.visionLine("gone", nil) + "\n").write(to: url, atomically: true, encoding: .utf8)
    let (read, lines) = Cleanup.readVision(url)
    #expect(read["u"] == vr(-0.25, utility: true, []))  // the print stays on disk
    #expect(read["gone"] == .some(nil))
    #expect(lines["u"] == 0..<line.utf8.count)
    #expect(Cleanup.readPrints(url, [("u", lines["u"]!)]) == ["u": [0.5, -1]])
}

@Test func printsLeaveRAMOncePaired() async throws {
    let photos = atHours(["a": 1, "b": 3, "c": 5])
    let lib = FakeLibrary(photos, vision: ["c": vr(0.5, [0.1])])
    let (c, _) = try await makeCleanup(photos, vision: ["a": vr(0.5, [0]), "b": vr(0.5, [3])], library: lib)
    _ = try await c.pass("similar")
    await settle(c)
    let (vision, near) = await (c.vision, c.near)
    #expect(vision.values.allSatisfy { $0?.print.isEmpty ?? true })
    #expect(vision["c"]??.score == 0.5)
    #expect(near == ["a": ["c"], "c": ["a"]])  // c, analysed now, paired with a's print read back from disk
}

@Test func aBurstAcrossMidnightStaysOneBurst() async throws {
    let midnight = Calendar.current.startOfDay(for: t0)
    let photos = [("a", -10.0), ("b", 10)].map { Photo(uuid: $0.0, date: midnight.addingTimeInterval($0.1)) }
    let (c, _) = try await makeCleanup(photos, vision: ["a": vr(0.5, [0]), "b": vr(0.5, [0])])
    #expect(try await c.pass("bursts").groups.map { $0.photos.map(\.uuid) } == [["a", "b"]])
    #expect(try await c.pass("similar").groups.isEmpty)
}

@Test func allDeleteMeCountsAsWaitingAndEveryPassSkipsIt() async throws {
    #expect(Passes.waitingAlbum(in: ["Trip", "All - Delete Me"]) == "All - Delete Me")
    let filed = Photo(uuid: "a", screenshot: true, albums: ["All - Delete Me"])
    let other = Photo(uuid: "b", screenshot: true)
    let (c, _) = try await makeCleanup([filed, other], judge: FakeJudge(off: "off"), keepAlbumPhotos: false)
    for kind in ["screenshots", "bursts"] {
        #expect(try await c.candidates(kind).map(\.uuid).filter { $0 == "a" }.isEmpty)
    }
    #expect(try await c.pass("screenshots").photos.map(\.photo.uuid) == ["b"])
    let plain = [Photo(uuid: "a", albums: ["All - Delete Me"]), Photo(uuid: "b")]
    let (d, _) = try await makeCleanup(plain, keepAlbumPhotos: false)
    #expect(try await d.candidates("low-quality").map(\.uuid) == ["b"])
    #expect(try await d.candidates("paperwork").map(\.uuid) == ["b"])
}

@Test func aKeepInOnePassHidesThePhotoFromEveryPass() async throws {
    let p = Photo(uuid: "a", date: .now, albums: [Passes.keepAlbum])
    let (c, _) = try await makeCleanup([p], keepAlbumPhotos: false)
    #expect(try await c.candidates("similar").isEmpty)
    #expect(try await c.candidates("low-quality").isEmpty)
}

@Test func editedShotWinsTheBurst() async throws {
    var photos = dated(["a": 0, "b": 10, "c": 20])
    photos[0].edited = true
    let scores = ["a": vr(0.1), "b": vr(0.9), "c": vr(0.5)]
    let (c, _) = try await makeCleanup(photos, vision: scores)
    #expect(try await c.pass("bursts").groups.map(\.best) == ["a"])

    photos[2].edited = true  // two edited: the higher score wins
    let (c2, _) = try await makeCleanup(photos, vision: scores)
    #expect(try await c2.pass("bursts").groups.map(\.best) == ["c"])
}

@Test func editedShotWinsTheSimilarGroup() async throws {
    var photos = atHours(["a": 1, "b": 3, "c": 5])
    photos[0].edited = true
    photos[2].edited = true
    let vision: [String: VisionResult?] = ["a": vr(0.1, [0]), "b": vr(0.9, [0.2]), "c": vr(0.5, [0.4])]
    let (c, _) = try await makeCleanup(photos, vision: vision)
    #expect(try await c.pass("similar").groups.map(\.best) == ["c"])
}

// MARK: Videos

@Test func videoCandidatesAreVideosOnly() {
    let photos = [
        Photo(uuid: "v", isMovie: true, duration: 5),
        Photo(uuid: "fav", isMovie: true, favorite: true),
        Photo(uuid: "mine", isMovie: true, albums: ["Trip to Goa"]),
        Photo(uuid: "p"), Photo(uuid: "s", screenshot: true),
    ]
    let ignore = loadIgnoreAlbums(dir: tempDir())
    #expect(candidatePhotos(photos, ignoring: ignore, kind: .video).map(\.uuid) == ["v"])
    #expect(candidatePhotos(photos, ignoring: ignore).map(\.uuid) == ["p"])  // other passes exclude videos
}

@Test func videosPassIsLongestFirstWithoutVision() async throws {
    let vids = [
        Photo(uuid: "a", isMovie: true, duration: 3), Photo(uuid: "b", isMovie: true, duration: 90),
        Photo(uuid: "c", isMovie: true, duration: 1), Photo(uuid: "p"),
    ]
    let (c, lib) = try await makeCleanup(vids)
    #expect(try await c.pass("videos").photos.map(\.photo.uuid) == ["b", "a", "c"])
    #expect(await c.counts()["videos"] == .some(3))
    #expect(lib.visionCalls.withLock { $0.isEmpty })
    for k in ["screenshots", "paperwork", "low-quality", "bursts", "similar"] {
        #expect(try await c.candidates(k).allSatisfy { !$0.isMovie })
        #expect(try await c.pass(k).photos.isEmpty)
    }
}

@Test func durationLabel() {
    #expect(Photo(uuid: "a", isMovie: true, duration: 5).durationLabel == "0:05")
    #expect(Photo(uuid: "a", isMovie: true, duration: 74.6).durationLabel == "1:15")
    #expect(Photo(uuid: "a", isMovie: true, duration: 3600).durationLabel == "60:00")
    #expect(Photo(uuid: "a", duration: 5).durationLabel == nil)
}

@Test func libraryIndexMatchesSizeAndTimeAcrossZones() {
    let t = Date(timeIntervalSince1970: 1_400_000_000.7)
    let index = LibraryIndex([(id: "a", date: t, width: 4032, height: 3024)])
    #expect(index.match(date: t, width: 4032, height: 3024) == "a")
    #expect(index.match(date: t, width: 3024, height: 4032) == "a")
    let named = { (id: String) in id == "a" }
    // EXIF clock in India
    #expect(index.match(date: t + 5.5 * 3600, width: 4032, height: 3024, confirm: named) == "a")
    #expect(index.match(date: t - 8 * 3600, width: 4032, height: 3024, confirm: named) == "a")
    #expect(index.match(date: t + 7 * 60, width: 4032, height: 3024, confirm: named) == nil)
    #expect(index.match(date: t + 1, width: 4032, height: 3024, confirm: named) == nil)
    #expect(index.match(date: t + 15 * 3600, width: 4032, height: 3024, confirm: named) == nil)
    #expect(index.match(date: t, width: 4032, height: 3023) == nil)
}

@Test func libraryIndexTakesAnOffsetOnlyWhenConfirmed() {
    let t = Date(timeIntervalSince1970: 1_400_000_000)
    // A busy day: other shots of the same camera land on the new photo's second at some offset.
    let index = LibraryIndex([
        (id: "far", date: t - 9 * 3600, width: 4032, height: 3024),
        (id: "near", date: t - 5.5 * 3600, width: 4032, height: 3024),
        (id: "other", date: t - 3600, width: 4032, height: 3024),
    ])
    #expect(index.match(date: t, width: 4032, height: 3024) == nil)
    #expect(index.match(date: t, width: 4032, height: 3024, confirm: { $0 != "other" }) == "near")
    #expect(index.match(date: t, width: 4032, height: 3024, confirm: { $0 == "far" }) == "far")
    #expect(index.match(date: t - 3600, width: 4032, height: 3024) == "other")
}

@Test func libraryIndexAddsAsItGoes() {
    let t = Date(timeIntervalSince1970: 1_400_000_000)
    var seen = LibraryIndex()
    #expect(seen.match(date: t, width: 640, height: 480) == nil)
    seen.add(id: "Export/a.jpg", date: t, width: 640, height: 480)
    #expect(seen.match(date: t, width: 480, height: 640) == "Export/a.jpg")
    #expect(seen.match(date: t + 3600, width: 480, height: 640) == nil)
}

@Test func libraryIndexSkipsPhotosAlreadyMatched() {
    let t = Date(timeIntervalSince1970: 1_400_000_000)
    let index = LibraryIndex([(id: "a", date: t, width: 640, height: 480), (id: "b", date: t, width: 640, height: 480)])
    #expect(index.match(date: t, width: 640, height: 480, excluding: ["a"]) == "b")
    #expect(index.match(date: t, width: 640, height: 480, excluding: ["a", "b"]) == nil)
}

@Test func exportManifestNumbersCollidingNamesAndKeepsThemAcrossRuns() {
    var m = ExportManifest()
    #expect(m.stem(for: "a", dir: "2024/05", name: "IMG_0001") == "2024/05/IMG_0001")
    #expect(m.stem(for: "b", dir: "2024/05", name: "img_0001") == "2024/05/img_0001 (1)")
    #expect(m.stem(for: "c", dir: "2024/06", name: "IMG_0001") == "2024/06/IMG_0001")
    m.record(id: "a", modified: 1_700_000_000.123456, stem: "2024/05/IMG_0001")
    m.record(id: "b", modified: 5, stem: "2024/05/img_0001 (1)")

    var rerun = ExportManifest(tsv: m.tsv)
    #expect(rerun.isCurrent(id: "a", modified: 1_700_000_000.123456))
    #expect(!rerun.isCurrent(id: "b", modified: 6))
    #expect(!rerun.isCurrent(id: "c", modified: 0))
    #expect(rerun.stem(for: "b", dir: "2025/01", name: "other") == "2024/05/img_0001 (1)")
    #expect(rerun.stem(for: "d", dir: "2024/05", name: "IMG_0001") == "2024/05/IMG_0001 (2)")
}
