import Foundation

/// What a pass shows: its photos (or, for bursts, groups with the best shot) and progress.
public struct PassResult: Sendable {
    public var photos: [PassPhoto] = []
    public var groups: [BurstGroup] = []
    /// Vision aesthetics score of each analysed photo in the pass.
    public var scores: [String: Double] = [:]
    /// Worst-face capture quality, in groups whose best shot faces took part in picking.
    public var faces: [String: Double] = [:]
    public var progress = JobProgress()
}

/// A photo in a pass, with the model's verdict where the pass has one.
public struct PassPhoto: Sendable, Hashable, Identifiable {
    public var photo: Photo
    public var verdict: Verdict?
    public var id: String { photo.uuid }

    public init(photo: Photo, verdict: Verdict? = nil) {
        self.photo = photo
        self.verdict = verdict
    }
}

/// Shots of one burst; `best` is the uuid of the one to keep.
public struct BurstGroup: Sendable, Hashable {
    public var photos: [Photo]
    public var best: String
}

public enum CleanupError: Error, Equatable {
    case unknownPass
}

extension CleanupError: CustomStringConvertible {
    public var description: String {
        switch self {
        case .unknownPass: "Unknown pass."
        }
    }
}

/// The app's state and background work: the photo list, the Vision analysis, the verdict
/// queue, commits and the on-disk caches.
public actor Cleanup {
    let library: any PhotoLibrary
    let judge: any Judge
    let cacheDir: URL
    /// Holds `decisionsLog`. Not a cache: macOS may purge Caches, and the log is the only record.
    let logDir: URL
    let ignoreAlbums: Set<String>
    /// False: photos in the user's own albums can be candidates too.
    let keepAlbumPhotos: Bool
    /// With keepAlbumPhotos off, the albums that still protect their photos.
    let safeAlbums: Set<String>
    /// Set at startup when verdicts can't run here; shown in the UI instead of verdicts.
    public let verdictsOff: String?

    // Cache names keep the hashes the Python version derived from its helpers' sources, so
    // existing caches carry over. Change a name to recompute: vision when image sizes or
    // requests change, verdicts when the prompt or kinds change.
    static let visionCache = "vision-38db2b8a.jsonl"
    static let verdictCache = "verdicts-66bf2472.jsonl"
    static let decisionsLog = "decisions.jsonl"

    public private(set) var photos: [Photo] = []  // newest first
    var byUUID: [String: Photo] = [:]
    /// The photo list is read once and never sees album changes, so commits are tracked here.
    var committed: Set<String> = []
    /// Confirmed in the app and not yet applied to Photos: out of every pass, like `committed`.
    var held: Set<String> = []

    /// nil: no local image. Prints are dropped once paired into `near`: 3 KB each, ~600 MB at 200k photos.
    var vision: [String: VisionResult?] = [:]
    /// Each analysed photo's look-alikes (`nearPairs`), all grouping asks of a print.
    var near: [String: Set<String>] = [:]
    /// Each photo's line in the Vision cache, to read its print back when a photo it may pair with is analysed.
    var visionLines: [String: Range<Int>] = [:]
    /// Bumped whenever a grouped pass's inputs change (photo list, commits, Vision results), so
    /// Bursts and Similar regroup only then: Similar takes ~0.5 s at 200k photos.
    var generation = 0
    var groupCache: [String: (generation: Int, groups: [[Photo]])] = [:]
    /// The generation each grouped pass last logged how often faces changed its picks.
    var facePicksLogged: [String: Int] = [:]
    var visionQueue: [String] = []
    var visionProgress = JobProgress()
    var visionRunning = false

    var verdicts: [String: Verdict] = [:]
    var verdictQueue: [Photo] = []
    var inflight: Set<String> = []  // queued or being judged; "pending" is its size
    /// Photos the model couldn't judge (e.g. its safety guardrails refused); retried after a
    /// restart, not on every poll, or the progress bar never finishes.
    var unjudgeable: Set<String> = []
    var classify = JobProgress()
    var classifierRunning = false

    public init(
        library: any PhotoLibrary, judge: any Judge, cacheDir: URL, ignoreAlbums: Set<String>,
        keepAlbumPhotos: Bool = true, safeAlbums: Set<String> = [], verdictsOff: String? = nil, logDir: URL? = nil
    ) {
        self.library = library
        self.judge = judge
        self.cacheDir = cacheDir
        self.logDir = logDir ?? cacheDir
        if self.logDir != cacheDir { Self.moveDecisionsLog(from: cacheDir, to: self.logDir) }
        self.ignoreAlbums = ignoreAlbums
        self.keepAlbumPhotos = keepAlbumPhotos
        self.safeAlbums = safeAlbums
        self.verdictsOff = verdictsOff
    }

    /// Reads the photo list and the disk caches. Call once at startup. Off the actor, side by side:
    /// the Vision cache alone takes ~3.6 s for 38k photos, and in init it froze the window.
    public func load() async throws {
        let library = library
        let (visionURL, verdictURL) = (
            cacheDir.appendingPathComponent(Self.visionCache), cacheDir.appendingPathComponent(Self.verdictCache)
        )
        async let caches = offload { (Self.readVision(visionURL), Self.readVerdicts(verdictURL)) }
        let all = try await offload { try library.photos() }
        let ((read, lines), verdicts) = try await caches
        photos = all.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        byUUID = Dictionary(photos.map { ($0.uuid, $0) }, uniquingKeysWith: { a, _ in a })
        let photos = photos
        near = try await offload { Self.pairAll(photos, read, lines, visionURL) }
        (vision, visionLines, self.verdicts) = (read, lines, verdicts)
        generation += 1
    }

    // MARK: Passes

    /// A pass's photos, before any model judgement, minus those already filed.
    func candidates(_ kind: String) throws -> [Photo] {
        let found: [Photo]
        switch kind {
        case "screenshots":
            found = candidatePhotos(
                photos, ignoring: ignoreAlbums, kind: .screenshot, keepAlbumPhotos: keepAlbumPhotos,
                safeAlbums: safeAlbums)
        case "videos":
            found = candidatePhotos(
                photos, ignoring: ignoreAlbums, kind: .video, keepAlbumPhotos: keepAlbumPhotos,
                safeAlbums: safeAlbums)
        case "paperwork", "low-quality":
            found = candidatePhotos(
                photos, ignoring: ignoreAlbums, keepAlbumPhotos: keepAlbumPhotos,
                safeAlbums: safeAlbums)
        case "bursts", "similar":
            found = candidatePhotos(
                photos, ignoring: ignoreAlbums, requireValidDate: true, keepAlbumPhotos: keepAlbumPhotos,
                safeAlbums: safeAlbums)
        default: throw CleanupError.unknownPass
        }
        return found.filter {
            !committed.contains($0.uuid) && !held.contains($0.uuid) && !$0.albums.contains(Passes.keepAlbum)
                && Passes.waitingAlbum(in: $0.albums) == nil
        }
    }

    func unprotected(_ p: Photo) -> Bool {
        suggestable(p, ignoring: ignoreAlbums, keepAlbumPhotos: keepAlbumPhotos, safeAlbums: safeAlbums)
            && !p.albums.contains(Passes.keepAlbum)
    }

    /// Narrow Paperwork and Low Quality by the Vision analysis done so far, and its progress.
    func analysed(_ kind: String, _ photos: [Photo], threshold: Double) -> ([Photo], JobProgress) {
        let progress = startVision(photos)
        let narrowed: [Photo]
        switch kind {
        case "paperwork": narrowed = photos.filter { (vision[$0.uuid] ?? nil)?.utility == true }
        case "low-quality":
            narrowed = photos.filter { ((vision[$0.uuid] ?? nil)?.score).map { $0 <= threshold } ?? false }
        default: narrowed = photos
        }
        return (narrowed, progress)
    }

    func bursts(_ photos: [Photo]) -> [[Photo]] {
        let dated = photos.sorted { ($0.date ?? .distantPast) < ($1.date ?? .distantPast) }
        return groupByTime(dated, window: Passes.burstWindow, minSize: 2).flatMap { splitSimilar($0, near: near) }
    }

    /// Same-scene groups across a day, leaving out photos already in a Bursts group.
    func similar(_ photos: [Photo]) -> [[Photo]] {
        let inBursts = Set(groups("bursts", (try? candidates("bursts")) ?? []).joined().map(\.uuid))
        return groupSimilar(photos.filter { !inBursts.contains($0.uuid) }, near: near)
    }

    /// The groups of a grouped pass, oldest first. `photos` is always the pass's candidates.
    func groups(_ kind: String, _ photos: [Photo]) -> [[Photo]] {
        if let c = groupCache[kind], c.generation == generation { return c.groups }
        let g = kind == "bursts" ? bursts(photos) : similar(photos)
        groupCache[kind] = (generation, g)
        return g
    }

    func score(_ p: Photo) -> Double { (vision[p.uuid] ?? nil)?.score ?? -2 }  // unanalysed sort last
    func face(_ p: Photo) -> Double? { (vision[p.uuid] ?? nil)?.face }

    /// An edited shot wins; then, where the group has faces, the best worst face; then the highest
    /// score. First max wins ties: the earliest shot. `faced`: faces took part.
    func bestShot(_ g: [Photo], faces: Bool = true) -> (best: String, faced: Bool) {
        let pool = g.contains(where: \.edited) ? g.filter(\.edited) : g
        let faced = faces && pool.allSatisfy { face($0) != nil } && pool.contains { face($0)! > 0 }
        // ponytail: faces within 0.1 tie, so the score decides; tune by eye if picks look wrong.
        func rank(_ p: Photo) -> (Double, Double) { (faced ? (face(p)! * 10).rounded() : 0, score(p)) }
        return (pool.reduce(pool[0]) { rank($1) > rank($0) ? $1 : $0 }.uuid, faced)
    }

    public func pass(_ kind: String, threshold: Double = Passes.lowQualityMax) throws -> PassResult {
        var photos = try candidates(kind)
        var result = PassResult()
        if Passes.plain.contains(kind) {  // no Vision, no verdicts; newest first, Videos longest first
            if kind == "videos" { photos.sort { $0.duration > $1.duration } }
            result.photos = photos.map { PassPhoto(photo: $0) }
            return result
        }
        if kind != "screenshots" { (photos, result.progress) = analysed(kind, photos, threshold: threshold) }
        for p in photos { if let s = (vision[p.uuid] ?? nil)?.score { result.scores[p.uuid] = s } }
        if kind == "low-quality" { photos.sort { score($0) < score($1) } }  // surest deletes first
        if Passes.grouped.contains(kind) {
            let found = groups(kind, photos)
            // Photos analysed before faces were: analysed again, once, to pick by face.
            let unchecked = found.joined().filter { (vision[$0.uuid] ?? nil).map { $0.face == nil } ?? false }
            if !unchecked.isEmpty, result.progress.pending == 0 {
                result.progress = startVision(unchecked, again: true)
            }
            var byFace = 0
            result.groups = found.reversed().map { g in  // newest group first
                let (best, faced) = bestShot(g)
                if faced {
                    byFace += best == bestShot(g, faces: false).best ? 0 : 1
                    for p in g { if let f = face(p) { result.faces[p.uuid] = f } }
                }
                return BurstGroup(photos: g, best: best)
            }
            if result.progress.pending == 0, facePicksLogged[kind] != generation {
                facePicksLogged[kind] = generation
                print("\(kind): faces changed the best shot in \(byFace) of \(found.count) groups")
                fflush(stdout)
            }
            return result
        }
        if Passes.verdictKinds.contains(kind) {
            startClassifier(photos, first: kind == "paperwork")
            if result.progress.pending == 0 { result.progress = classify }  // Vision first, then the model
        }
        if kind == "screenshots" {  // a photo marked before its verdict would read Keep
            photos = photos.filter { !awaitingVerdict($0) }
        }
        if kind == "paperwork" {
            // Unjudged photos appear once classified; "picture" means the model's own Vision
            // check said it isn't a utility image after all.
            photos = photos.filter { (verdicts[$0.uuid]?.kind ?? "picture") != "picture" }
        }
        result.photos = photos.map {
            PassPhoto(
                photo: $0, verdict: Passes.verdictKinds.contains(kind) ? passVerdict(kind, verdicts[$0.uuid]) : nil)
        }
        return result
    }

    /// Photos per pass, or nil where knowing it needs work not done yet.
    public func hold(_ ids: Set<String>) {
        guard ids != held else { return }
        held = ids
        generation += 1
    }

    public func counts() -> [String: Int?] { toReview().mapValues { $0?.count } }

    /// Each pass's photos left to review, nil while Vision or verdicts still run; in Bursts and
    /// Similar only the photos in a group.
    public func toReview() -> [String: [Photo]?] {
        var out: [String: [Photo]?] = [:]
        for (kind, _) in Passes.all {
            guard let found = try? candidates(kind) else { continue }
            if Passes.plain.contains(kind) {
                out[kind] = found
                continue
            }
            if kind == "screenshots" {
                if verdictsOff == nil { startClassifier(found) }
                out[kind] = found.contains(where: awaitingVerdict) ? .some(nil) : found
                continue
            }
            let done = found.allSatisfy { vision.keys.contains($0.uuid) }
            let (narrowed, _) = analysed(kind, found, threshold: Passes.lowQualityMax)
            if !done {
                out[kind] = .some(nil)  // the background Vision analysis is still running
            } else if kind == "paperwork" {
                // Verdicts start once Vision is done, so the count comes without opening the pass. As in
                // `pass`, photos without a verdict (unjudgeable, or verdicts off) don't count.
                if verdictsOff == nil { startClassifier(narrowed, first: true) }
                let judged = !narrowed.contains(where: awaitingVerdict)
                out[kind] =
                    judged ? narrowed.filter { (verdicts[$0.uuid]?.kind ?? "picture") != "picture" } : .some(nil)
            } else if Passes.grouped.contains(kind) {
                out[kind] = groups(kind, narrowed).flatMap { $0 }
            } else {
                out[kind] = narrowed
            }
        }
        return out
    }

    // MARK: Vision analysis

    /// The Vision analysis, whichever pass started it: the sidebar shows it until counts are known.
    public func visionStatus() -> JobProgress { visionProgress }

    /// The verdict queue, and the passes with photos in it (a screenshot is Screenshots', the rest
    /// Paperwork's): the sidebar shows the job on those rows.
    public func verdictStatus() -> (progress: JobProgress, passes: Set<String>) {
        (classify, Set(inflight.compactMap { byUUID[$0].map { $0.screenshot ? "screenshots" : "paperwork" } }))
    }

    /// Queue photos not yet analysed; returns the analysis progress.
    @discardableResult
    public func startVision(_ photos: [Photo], again: Bool = false) -> JobProgress {
        let queued = Set(visionQueue)
        let todo = photos.map(\.uuid).filter { (again || !vision.keys.contains($0)) && !queued.contains($0) }
        if !todo.isEmpty {
            let total = todo.count + (visionQueue.isEmpty ? 0 : visionProgress.total)
            visionQueue += todo
            visionProgress = JobProgress(pending: visionQueue.count, total: total)
            if !visionRunning {
                visionRunning = true
                Task.detached { await self.drainVision() }
            }
        }
        return visionProgress
    }

    func drainVision() async {
        let library = library
        let start = ContinuousClock.now
        var done = 0
        // Batches stay queued until saved, so a request meanwhile doesn't queue them again.
        while let batch = nextVisionBatch() {
            guard let results = try? await offload({ library.vision(batch) }) else { return finishVision() }
            record(results, count: batch.count)
            done += batch.count
        }
        print(
            "Vision: \(done) photos in \((ContinuousClock.now - start).formatted(.units(allowed: [.seconds], fractionalPart: .show(length: 1)))), \(memoryLabel())"
        )
        fflush(stdout)
    }

    func nextVisionBatch() -> [String]? {
        guard !visionQueue.isEmpty else {
            visionRunning = false
            return nil
        }
        return Array(visionQueue.prefix(20))
    }

    func finishVision() {
        visionQueue.removeAll()
        visionProgress = JobProgress(error: "Vision analysis failed")
        visionRunning = false
    }

    func record(_ results: [String: VisionResult?], count: Int) {
        // A photo analysed again for faces whose image has since left this Mac keeps its old
        // analysis, checked for faces this run only: it is retried next launch.
        let lost = results.filter { $0.value == nil && (vision[$0.key] ?? nil) != nil }.keys
        for uuid in lost { vision[uuid]??.face = 0 }
        let results = results.filter { !lost.contains($0.key) }
        let lines = results.map { ($0.key, Self.visionLine($0.key, $0.value)) }
        if var at = appendLines(Self.visionCache, lines.map(\.1)) {
            for (uuid, line) in lines {
                visionLines[uuid] = at..<(at + line.utf8.count)
                at += line.utf8.count + 1
            }
        }
        pairFresh(results)
        vision.merge(results.mapValues { $0.map(\.withoutPrint) }) { $1 }
        generation += 1
        visionQueue.removeFirst(min(count, visionQueue.count))
        visionProgress.pending = visionQueue.count
    }

    /// Pairs newly analysed photos with each other and with analysed photos they may pair with:
    /// the same day or within `burstWindow`, their prints read back from the cache.
    func pairFresh(_ results: [String: VisionResult?]) {
        let fresh = Self.shots(results.keys.compactMap { byUUID[$0] }, results)
        guard !fresh.isEmpty else { return }
        let cal = Calendar.current
        let spans = fresh.map { s in
            let (from, to) = (s.photo.date! - Passes.burstWindow, s.photo.date! + Passes.burstWindow)
            return cal.startOfDay(for: from)..<cal.dateInterval(of: .day, for: to)!.end
        }
        let old = photos.filter { p in
            guard results[p.uuid] == nil, let d = p.date, let v = vision[p.uuid] ?? nil, !v.utility else {
                return false
            }
            return spans.contains { $0.contains(d) }
        }
        let prints = Self.readPrints(
            cacheDir.appendingPathComponent(Self.visionCache),
            old.compactMap { p in visionLines[p.uuid].map { (p.uuid, $0) } })
        let shots = fresh + old.compactMap { p in prints[p.uuid].map { (p, $0) } }
        near.merge(nearPairs(shots, fresh: Set(fresh.map(\.photo.uuid)))) { $0.union($1) }
    }

    /// The dated, analysed photos that aren't utility images, with their prints: what `nearPairs` compares.
    static func shots(_ photos: [Photo], _ vision: [String: VisionResult?]) -> [(photo: Photo, print: [Float])] {
        photos.compactMap { p in
            guard p.date != nil, let v = vision[p.uuid] ?? nil, !v.utility else { return nil }
            return (p, v.print)
        }
    }

    // MARK: Verdicts

    /// No verdict yet, but one may still come: never true with verdicts off.
    func awaitingVerdict(_ p: Photo) -> Bool {
        verdictsOff == nil && verdicts[p.uuid] == nil && !unjudgeable.contains(p.uuid)
    }

    /// Queue unjudged photos; one task judges them in order, whichever pass asked. `first` puts them
    /// ahead of photos already waiting, so Paperwork isn't stuck behind every screenshot.
    func startClassifier(_ photos: [Photo], first: Bool = false) {
        if let verdictsOff {
            classify = JobProgress(error: verdictsOff)
            return
        }
        let todo = photos.filter {
            verdicts[$0.uuid] == nil && !inflight.contains($0.uuid) && !unjudgeable.contains($0.uuid)
        }
        guard !todo.isEmpty else { return }
        let total = todo.count + (inflight.isEmpty ? 0 : classify.total)
        if first { verdictQueue.insert(contentsOf: todo, at: 0) } else { verdictQueue += todo }
        inflight.formUnion(todo.map(\.uuid))
        classify = JobProgress(pending: inflight.count, total: total, verdicts: true)
        if !classifierRunning {
            classifierRunning = true
            Task.detached { await self.drainClassifier() }
        }
    }

    func drainClassifier() async {
        let judge = judge
        while let photo = nextToJudge() {
            let verdict = await judge.judge(photo)
            recordVerdict(photo.uuid, verdict)
        }
    }

    func nextToJudge() -> Photo? {
        guard !verdictQueue.isEmpty else {
            classifierRunning = false
            return nil
        }
        return verdictQueue.removeFirst()
    }

    func recordVerdict(_ uuid: String, _ verdict: Verdict?) {
        if let verdict {
            verdicts[uuid] = verdict
            appendLines(Self.verdictCache, [Self.verdictLine(uuid, verdict)])
        } else {
            unjudgeable.insert(uuid)
        }
        inflight.remove(uuid)
        classify.pending = inflight.count
    }

    // MARK: Commit

    public struct Applied: Sendable, Equatable {
        public var deleted: [String]
        public var kept: [String]
    }

    /// Deletes `delete` after one macOS confirmation (Photos keeps them in Recently Deleted for
    /// 30 days), then files `keep` into `Passes.keepAlbum`. Both map a uuid to its pass. nil when the
    /// user cancels: nothing changes. Photos no longer in the library are skipped, and so are deletes
    /// of favorites and photos an album protects, as in `candidates`.
    public func apply(delete: [String: String], keep: [String: String]) async throws -> Applied? {
        let doomed = delete.keys.filter { byUUID[$0].map(unprotected) ?? false }
        let kept = keep.keys.filter { byUUID[$0] != nil && delete[$0] == nil }
        let library = library
        if !doomed.isEmpty {
            guard try await offload({ try library.delete(uuids: doomed) }) > 0 else { return nil }
            forget(doomed)
        }
        if !kept.isEmpty {
            _ = try await offload { try library.add(album: Passes.keepAlbum, uuids: kept) }
            committed.formUnion(kept)
        }
        generation += 1
        logDecisions(doomed.map { ($0, delete[$0], "delete") } + kept.map { ($0, keep[$0], "keep") })
        return Applied(deleted: doomed, kept: kept)
    }

    /// Deletes the photos of `uuids` that sit in a Delete Me album now, after macOS confirms; they stay in
    /// Recently Deleted for 30 days. `left`: photos moved out of Delete Me in Photos since launch, never
    /// deleted. `deleted` is empty when the user cancels.
    public func delete(_ uuids: [String]) async throws -> (deleted: [String], left: [String]) {
        let library = library
        let waiting = try await offload { try library.waitingMembers() }
        let listed = uuids.filter { byUUID[$0].map { Passes.waitingAlbum(in: $0.albums) != nil } ?? false }
        let left = listed.filter { !waiting.contains($0) }
        let doomed = listed.filter(waiting.contains)
        if !left.isEmpty {
            leaveWaiting(left)
            generation += 1
        }
        guard !doomed.isEmpty, try await offload({ try library.delete(uuids: doomed) }) > 0 else { return ([], left) }
        forget(doomed)
        generation += 1
        logDecisions(doomed.map { ($0, nil, "delete") })
        return (doomed, left)
    }

    private func leaveWaiting(_ uuids: [String]) {
        let ids = Set(uuids)
        for i in photos.indices where ids.contains(photos[i].uuid) {
            photos[i].albums.removeAll { Passes.waitingAlbum(in: [$0]) != nil }
            byUUID[photos[i].uuid] = photos[i]
        }
    }

    private func forget(_ uuids: [String]) {
        let gone = Set(uuids)
        photos.removeAll { gone.contains($0.uuid) }
        for u in gone { byUUID[u] = nil }
        committed.subtract(gone)
    }

    /// One line per photo deleted or kept, for counts to date. The verdict fields, for the model's
    /// accuracy, appear only when the photo's pass showed a verdict.
    func logDecisions(_ decided: [(uuid: String, kind: String?, decision: String)]) {
        let now = ISO8601DateFormatter().string(from: .now)
        appendLines(
            Self.decisionsLog,
            decided.map { uuid, kind, decision in
                var row: [String: Any] = ["uuid": uuid, "decision": decision, "ts": now]
                if let kind {
                    row["kind"] = kind
                    if Passes.verdictKinds.contains(kind), let v = passVerdict(kind, verdicts[uuid]) {
                        row["verdict_kind"] = v.kind
                        row["verdict_keep"] = v.keep
                    }
                }
                return jsonLine(row)
            }, in: logDir)
    }

    /// Moves a decisions log that older versions wrote in the cache folder, appending it to any log
    /// already in `dir`. On a failed write the old file stays, to be moved on the next launch.
    static func moveDecisionsLog(from cache: URL, to dir: URL) {
        let fm = FileManager.default
        let old = cache.appendingPathComponent(decisionsLog)
        let new = dir.appendingPathComponent(decisionsLog)
        guard let data = fm.contents(atPath: old.path) else { return }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        if let h = try? FileHandle(forWritingTo: new) {
            defer { try? h.close() }
            guard (try? h.seekToEnd()) != nil, (try? h.write(contentsOf: data)) != nil else { return }
        } else {
            guard (try? data.write(to: new)) != nil else { return }
        }
        try? fm.removeItem(at: old)
    }

    // MARK: Cache files (JSON lines)

    /// Returns the byte offset the first line was written at, nil when nothing was written.
    @discardableResult
    func appendLines(_ name: String, _ lines: [String], in dir: URL? = nil) -> Int? {
        guard !lines.isEmpty else { return nil }
        let dir = dir ?? cacheDir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name)
        let data = Data((lines.joined(separator: "\n") + "\n").utf8)
        if let h = try? FileHandle(forWritingTo: url) {
            defer { try? h.close() }
            guard let end = try? h.seekToEnd(), (try? h.write(contentsOf: data)) != nil else { return nil }
            return Int(end)
        }
        return (try? data.write(to: url)) != nil ? 0 : nil
    }

    static func visionLine(_ uuid: String, _ v: VisionResult?) -> String {
        guard let v else { return jsonLine(["uuid": uuid, "error": "no local image"]) }
        let data = v.print.withUnsafeBufferPointer { Data(buffer: $0) }
        var row: [String: Any] = [
            "uuid": uuid, "print": data.base64EncodedString(), "ptype": 1, "utility": v.utility, "score": v.score,
        ]
        row["face"] = v.face
        return jsonLine(row)
    }

    /// Each photo's analysis without its print (nil: none possible) and the byte range of its line;
    /// a later line wins. Prints stay on disk: `readPrints` reads them back.
    static func readVision(_ url: URL) -> (results: [String: VisionResult?], lines: [String: Range<Int>]) {
        var out: [String: VisionResult?] = [:]
        var lines: [String: Range<Int>] = [:]
        guard let data = try? Data(contentsOf: url, options: .alwaysMapped) else { return (out, lines) }
        var start = data.startIndex
        while start < data.endIndex {
            let end = data[start...].firstIndex(of: UInt8(ascii: "\n")) ?? data.endIndex
            autoreleasepool {  // JSONSerialization's objects otherwise pile up until the read ends
                if let row = (try? JSONSerialization.jsonObject(with: data[start..<end])) as? [String: Any],
                    let uuid = row["uuid"] as? String
                {
                    out[uuid] = .some(visionRow(row, print: false))
                    lines[uuid] = start..<end
                }
            }
            start = end + 1
        }
        return (out, lines)
    }

    /// The prints on these lines of the Vision cache.
    static func readPrints(_ url: URL, _ lines: [(uuid: String, range: Range<Int>)]) -> [String: [Float]] {
        guard let h = try? FileHandle(forReadingFrom: url) else { return [:] }
        defer { try? h.close() }
        var out: [String: [Float]] = [:]
        for (uuid, range) in lines {
            autoreleasepool {
                guard (try? h.seek(toOffset: UInt64(range.lowerBound))) != nil,
                    let data = try? h.read(upToCount: range.count),
                    let row = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
                    let v = visionRow(row)
                else { return }
                out[uuid] = v.print
            }
        }
        return out
    }

    /// Pairs every analysed photo a run of days at a time, so only those days' prints are in RAM:
    /// all at once peaked at 544 MB for 38k photos. A run breaks where `nearPairs` never compares
    /// across: a new day more than `burstWindow` after the last photo.
    static func pairAll(_ photos: [Photo], _ vision: [String: VisionResult?], _ lines: [String: Range<Int>], _ url: URL)
        -> [String: Set<String>]
    {
        let analysed = photos.filter { p in
            p.date != nil && lines[p.uuid] != nil && (vision[p.uuid] ?? nil).map { !$0.utility } == true
        }.sorted { $0.date! < $1.date! }
        var near: [String: Set<String>] = [:]
        var run: [Photo] = []
        func pairRun() {
            let prints = readPrints(url, run.map { ($0.uuid, lines[$0.uuid]!) })
            near.merge(nearPairs(run.compactMap { p in prints[p.uuid].map { (p, $0) } })) { $0.union($1) }
            run.removeAll(keepingCapacity: true)
        }
        for p in analysed {
            if let last = run.last?.date, !Calendar.current.isDate(last, inSameDayAs: p.date!),
                p.date!.timeIntervalSince(last) > Passes.burstWindow
            {
                pairRun()
            }
            run.append(p)
        }
        pairRun()
        return near
    }

    /// One cache line's analysis; `print: false` skips decoding the print, leaving it empty.
    static func visionRow(_ row: [String: Any], print: Bool = true) -> VisionResult? {
        guard row["error"] == nil, let b64 = row["print"] as? String,
            let utility = row["utility"] as? Bool, let score = row["score"] as? Double
        else { return nil }
        let face = row["face"] as? Double
        guard print else { return VisionResult(print: [], utility: utility, score: score, face: face) }
        guard let data = Data(base64Encoded: b64) else { return nil }
        let floats = floats(data, elementType: (row["ptype"] as? Int) == 2 ? .double : .float)
        return VisionResult(print: floats, utility: utility, score: score, face: face)
    }

    static func verdictLine(_ uuid: String, _ v: Verdict) -> String {
        jsonLine(["uuid": uuid, "keep": v.keep, "kind": v.kind, "reason": v.reason])
    }

    static func readVerdicts(_ url: URL) -> [String: Verdict] {
        var out: [String: Verdict] = [:]
        for row in readJSONLines(url) {
            if let uuid = row["uuid"] as? String, let keep = row["keep"] as? Bool, let kind = row["kind"] as? String {
                out[uuid] = Verdict(
                    keep: keep || !deletableKinds.contains(kind), kind: kind, reason: row["reason"] as? String ?? "")
            }
        }
        return out
    }
}

extension VisionResult {
    var withoutPrint: VisionResult { VisionResult(print: [], utility: utility, score: score, face: face) }
}

func jsonLine(_ obj: [String: Any]) -> String {
    (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys]))
        .flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
}

func readJSONLines(_ url: URL) -> [[String: Any]] {
    guard let text = try? String(contentsOf: url, encoding: .utf8) else { return [] }
    return text.split(whereSeparator: \.isNewline).compactMap {
        (try? JSONSerialization.jsonObject(with: Data($0.utf8))) as? [String: Any]
    }
}
