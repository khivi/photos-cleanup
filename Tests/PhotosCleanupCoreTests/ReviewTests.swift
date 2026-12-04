import Foundation
import Testing

@testable import PhotosCleanupCore

private func shots(_ ids: String...) -> [Photo] { ids.map { Photo(uuid: $0, screenshot: true) } }
private let keepV = Verdict(keep: true, kind: "receipt", reason: "r")
private let dropV = Verdict(keep: false, kind: "promo", reason: "r")

extension ReviewModel {
    /// Accept on every section, top to bottom.
    fileprivate func confirmEverySection() async {
        for g in groups { await confirm(g) }
    }
}

@MainActor
@Suite struct ReviewTests {
    @Test func editedPhotosStartKeep() async throws {
        let (c, _) = try await makeCleanup(
            [Photo(uuid: "q", edited: true), Photo(uuid: "r")], vision: ["q": vr(-0.9), "r": vr(-0.9)])
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("low-quality"))
        #expect(m.decisions == ["q": .keep, "r": .delete])

        var burst = dated(["x": 0, "y": 1, "z": 2])
        burst[0].edited = true
        burst[2].edited = true
        let (c2, _) = try await makeCleanup(burst, vision: ["x": vr(0.1), "y": vr(0.9), "z": vr(0.2)])
        let m2 = ReviewModel(cleanup: c2, dir: tempDir())
        await m2.select(.pass("bursts"))
        #expect(m2.decisions == ["x": .keep, "y": .delete, "z": .keep])
        #expect(["x", "y", "z"].map(m2.isBest) == [false, false, true])

        // Screenshots ignore edits.
        let (c3, _) = try await makeCleanup(
            [Photo(uuid: "s", screenshot: true, edited: true)], verdicts: ["s": dropV], judge: FakeJudge(off: "off"))
        let m3 = ReviewModel(cleanup: c3, dir: tempDir())
        await m3.select(.pass("screenshots"))
        #expect(m3.decisions == ["s": .delete])
        let (c4, _) = try await makeCleanup(
            [Photo(uuid: "t", screenshot: true, edited: true)], judge: FakeJudge(off: "off"))
        let m4 = ReviewModel(cleanup: c4, dir: tempDir())
        await m4.select(.pass("screenshots"))
        #expect(m4.decisions == ["t": .keep])
    }

    @Test func viewMenuTabsGetCommandDigits() {
        #expect(
            ReviewModel.menuTabs.map(\.title) == [
                ReviewModel.overviewTitle, "Screenshots", "Paperwork", "Bursts", "Similar", "Low Quality", "Videos",
                ReviewModel.unsureTitle, "Apply to Photos", "In Delete Me Albums",
            ])
        #expect(ReviewModel.menuKey(.overview) == "0")
        #expect(ReviewModel.menuKey(.pass("screenshots")) == "1")
        #expect(ReviewModel.menuKey(.unsure) == "7")
        #expect(ReviewModel.menuKey(.pending) == "8")
        for view in [ReviewView.deleted, .export, .importFolders] { #expect(ReviewModel.menuKey(view) == nil) }
    }

    @Test func shortVideosStartDeleteAndLongOnesKeep() async throws {
        let short = Photo(uuid: "s", isMovie: true, duration: Passes.accidentalVideoMax - 0.5)
        let edge = Photo(uuid: "e", isMovie: true, duration: Passes.accidentalVideoMax)
        let (c, _) = try await makeCleanup([short, edge, Photo(uuid: "l", isMovie: true, duration: 60)])
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("videos"))
        #expect(m.decisions == ["s": .delete, "e": .keep, "l": .keep])
        m.click("l")
        m.togglePreview()
        #expect(m.preview?.video == true)
        #expect(m.inspectorInfo()?.kind == "Video")
    }

    @Test func initialDecisionsPerPass() async throws {
        // Screenshots: delete only on a not-keep verdict; unjudged keeps.
        let (c, _) = try await makeCleanup(
            shots("a", "b", "c"), verdicts: ["a": dropV, "b": keepV],
            judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        #expect(m.decisions == ["a": .delete, "b": .keep, "c": .keep])

        // Bursts: best keeps, rest delete.
        let burst = dated(["x": 0, "y": 1, "z": 2])
        let (c2, _) = try await makeCleanup(burst, vision: ["x": vr(0.1), "y": vr(0.9), "z": vr(0.2)])
        let m2 = ReviewModel(cleanup: c2, dir: tempDir())
        await m2.select(.pass("bursts"))
        #expect(m2.decisions == ["x": .delete, "y": .keep, "z": .delete])
        #expect(["x", "y", "z"].map(m2.isBest) == [false, true, false])
        await m2.select(.pass("low-quality"))
        #expect(!m2.isBest("y"))  // the star is a Bursts-view mark

        // Low quality: everything starts delete.
        let (c3, _) = try await makeCleanup([Photo(uuid: "q")], vision: ["q": vr(-0.9)])
        let m3 = ReviewModel(cleanup: c3, dir: tempDir())
        await m3.select(.pass("low-quality"))
        #expect(m3.decisions == ["q": .delete])
    }

    @Test func deleteKeyTogglesKeepAndRemove() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        m.click("a")
        #expect(m.decisions["a"] == .keep && m.deleteKeyLabel == "Remove")
        m.deleteKey()
        #expect(m.decisions["a"] == .delete && m.touched == ["a"] && m.deleteKeyLabel == "Keep")
        m.deleteKey()
        #expect(m.decisions["a"] == .keep)
        m.mark(["b"], .unsure)
        m.click("b")
        m.deleteKey()  // Unsure isn't Remove: ⌫ marks it Remove
        #expect(m.decisions["b"] == .delete)
    }

    @Test func quitWarnsWhileMarksAreNotAccepted() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        #expect(m.quitWarning == nil)
        m.mark(["a"], .delete)
        #expect(m.quitWarning == "1 photo marked, not accepted")
        await m.select(.overview)  // marks are kept for the pass, still unaccepted
        #expect(m.quitWarning == "1 photo marked, not accepted")
        await m.select(.pass("screenshots"))
        m.mark(["b"], .keep)
        #expect(m.quitWarning == "2 photos marked, not accepted")
        await m.confirmEverySection()
        #expect(m.quitWarning == nil && m.pending.count == 2)
    }

    @Test func doubleTappedTogglesOnlyThatPhoto() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        m.click("a")
        m.click("b", toggle: true)
        m.doubleTapped("b")
        #expect(m.decisions == ["a": .keep, "b": .delete] && m.selected == ["b"])
        m.doubleTapped("b")
        #expect(m.decisions["b"] == .keep)
    }

    @Test func refreshKeepsTouchedAndTheShownSectionAndFollowsVerdictsElsewhere() async throws {
        var ps = dated(["a": 0, "s": 1, "b": 40 * 86_400])
        for i in ps.indices { ps[i].screenshot = true }
        let (c, _) = try await makeCleanup(ps, judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir(), defaults: freshDefaults())
        await m.select(.pass("screenshots"))
        #expect(m.decisions == ["a": .keep, "s": .keep, "b": .keep])
        #expect(m.currentGroup?.photos.map(\.id) == ["b"])
        m.mark(["a"], .delete)  // user: delete
        for (id, v) in [("a", keepV), ("s", dropV), ("b", dropV)] { await c.recordVerdict(id, v) }
        await m.refresh()
        #expect(m.decisions["a"] == .delete)  // touched stays
        #expect(m.decisions["s"] == .delete)
        #expect(m.decisions["b"] == .keep)
        #expect(m.photos.first { $0.id == "a" }?.verdict == keepV)
        await m.confirm()
        #expect(m.pending == ["b": Pending(pass: "screenshots", keep: true)])
    }

    @Test func screenshotsWaitForTheirVerdictsBeforeTheyAreMarked() async throws {
        let j = FakeJudge(["a": dropV, "b": keepV])
        j.gate.close()
        let (c, _) = try await makeCleanup(shots("a", "b"), judge: j)
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.refreshPassCounts()
        #expect(m.counts["screenshots"] == .some(nil))
        await m.select(.pass("screenshots"))
        #expect(m.photos.isEmpty)
        j.gate.open()
        await settle(c)
        await m.refresh()
        #expect(m.decisions == ["a": .delete, "b": .keep])
        await m.refreshPassCounts()
        #expect(m.counts["screenshots"] == 2)
    }

    @Test func scoreLineExplainsLowQualityAndTheStar() async throws {
        let ps = [Photo(uuid: "a"), Photo(uuid: "b"), Photo(uuid: "ok")]
        let (c, _) = try await makeCleanup(ps, vision: ["a": vr(-0.8), "b": vr(-0.95), "ok": vr(0.3)])
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("low-quality"))
        #expect(m.photos.map(\.id) == ["b", "a"])  // worst first
        m.click("a")
        #expect(m.scoreLine("a") == "Score -0.80 · Low Quality at -0.75 or below")
        m.togglePreview()
        #expect(m.preview?.reason == "Score -0.80 · Low Quality at -0.75 or below")

        var burst = dated(["x": 0, "y": 1, "z": 2])
        let (c2, _) = try await makeCleanup(burst, vision: ["x": vr(0.1), "y": vr(0.9), "z": vr(0.2)])
        let m2 = ReviewModel(cleanup: c2, dir: tempDir())
        await m2.select(.pass("bursts"))
        #expect(m2.scoreLine("y") == "Score 0.90 · ★ of 3")
        #expect(m2.scoreLine("x") == "Score 0.10 · ★ scored 0.90")

        burst[2].edited = true
        let (c3, _) = try await makeCleanup(burst, vision: ["x": vr(0.1), "y": vr(0.9), "z": vr(0.2)])
        let m3 = ReviewModel(cleanup: c3, dir: tempDir())
        await m3.select(.pass("bursts"))
        #expect(m3.scoreLine("z") == "Score 0.20 · ★ of 3, edited")
        #expect(m3.scoreLine("y") == "Score 0.90 · ★ is edited")
    }

    @Test func refreshAppendsNewCandidates() async throws {
        let ps = [Photo(uuid: "a"), Photo(uuid: "b")]
        let lib = FakeLibrary(ps, vision: ["a": vr(-0.9), "b": vr(-0.8)])
        let (c, _) = try await makeCleanup(ps, vision: ["a": vr(-0.9)], library: lib)
        lib.gate.close()  // b stays unanalysed during select
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("low-quality"))
        #expect(m.photos.map(\.id) == ["a"] && m.progress.pending == 1)
        m.mark(["a"], .keep)  // keep
        lib.gate.open()
        await settle(c)
        await m.refresh()
        #expect(m.photos.map(\.id) == ["a", "b"])
        #expect(m.decisions == ["a": .keep, "b": .delete])
        #expect(m.progress.pending == 0)
    }

    @Test func emptyPassSaysItIsStillWorking() async throws {
        let ps = [Photo(uuid: "b")]
        let lib = FakeLibrary(ps, vision: ["b": vr(-0.9)])
        let (c, _) = try await makeCleanup(ps, library: lib)
        lib.gate.close()
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("low-quality"))
        await m.refreshPassCounts()
        #expect(m.showsEmptyState && m.emptyStateLabel.hasPrefix("Still working. Analysing photos on this Mac: 0 of 1"))
        lib.gate.open()
        await settle(c)
        await m.refresh()
        await m.confirm()
        await m.refreshPassCounts()
        #expect(m.showsEmptyState && m.emptyStateLabel == ReviewModel.completeLabel)
    }

    @Test func confirmFilesAndUpdatesState() async throws {
        let (c, lib) = try await makeCleanup(
            shots("a", "b", "c"), verdicts: ["b": keepV, "a": dropV],
            judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        await m.confirmEverySection()
        await m.apply()
        let adds = lib.adds.withLock { $0 }
        #expect(lib.deletes.withLock { $0 } == [["a"]])
        #expect(adds.map(\.album) == [Passes.keepAlbum] && Set(adds[0].uuids) == ["b", "c"])
        #expect(m.photos.isEmpty && m.decisions.isEmpty)
        #expect(m.deleted.isEmpty)
        #expect(
            m.status
                == "Deleted 1 photo. Photos keeps them in Recently Deleted for 30 days. Kept 2 photos in “Photos Cleanup - Keep”."
        )
        #expect(!m.committing)
    }

    @Test func commitErrorSetsStatus() async throws {
        let lib = FakeLibrary(shots("a"), status: "denied")
        let (c, _) = try await makeCleanup([], judge: FakeJudge(off: "off"), library: lib)
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        m.mark(["a"], .delete)
        await m.confirmEverySection()  // into Pending: Photos isn't asked yet
        #expect(m.status == nil && m.pending.keys.sorted() == ["a"])
        await m.apply()
        #expect(m.status == "\(LibraryError.accessDenied)")
        #expect(m.pending.keys.sorted() == ["a"] && m.deleted.isEmpty)  // kept for the next Apply
    }

    @Test func deletedPhotosLeavePendingWhenTheKeepAlbumAddFails() async throws {
        let lib = FakeLibrary(shots("a", "b"))
        let c = Cleanup(
            library: AddFails(base: lib), judge: FakeJudge(), cacheDir: tempDir(), ignoreAlbums: [], verdictsOff: "off")
        try await c.load()
        let m = ReviewModel(cleanup: c, dir: tempDir(), defaults: freshDefaults())
        await m.select(.pass("screenshots"))
        m.mark(["a"], .delete)
        m.mark(["b"], .keep)
        await m.confirmEverySection()
        await m.apply()
        #expect(lib.deletes.withLock { $0 } == [["a"]])
        #expect(m.status == "\(LibraryError.failed("album refused"))")
        #expect(m.pending == ["b": Pending(pass: "screenshots", keep: true)])
    }

    @Test func applyWarnsWhenTheExportIsNotConnected() async throws {
        let (c, lib) = try await makeCleanup(shots("a"), judge: FakeJudge(off: "off"))
        let unplugged = tempDir().appending(path: "disk")
        let m = ReviewModel(
            cleanup: c, exporter: Exporter(library: lib, destination: unplugged), dir: tempDir(),
            defaults: freshDefaults())
        await m.select(.pass("screenshots"))
        m.mark(["a"], .delete)
        await m.confirmEverySection()
        await m.askApply()
        #expect(
            m.applyExportWarning
                == "Your export isn’t connected, so Photos may hold the only copy. Connect it and run Export first.")
    }

    @Test func labels() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b"), verdicts: ["a": dropV], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        #expect(
            ReviewModel.tabs.map(\.title) == [
                "Overview", "Screenshots", "Paperwork", "Bursts", "Similar", "Low Quality", "Videos", "Unsure",
                "Apply to Photos", "In Delete Me Albums", "Export", "Import",
            ])
        #expect(m.sidebar.map(\.title) == ["Cleanup", "Review"])
        await m.refreshCounts()
        #expect(badge(m, .unsure) == 0)  // an inbox: 0 shows
        #expect(badge(m, .deleted) == nil)
        await m.select(.pass("screenshots"))
        #expect(m.summary == "2 photos · keeping 1 · removing 1")
        #expect(m.banner == nil && !m.showsEmptyState)
        await m.confirmEverySection()
        await m.apply()
        #expect(badge(m, .deleted) == nil && m.showsEmptyState)
        #expect(m.banner == m.status && m.status?.hasPrefix("Deleted 1 photo.") == true)
        #expect("\(LibraryError.accessDenied)".hasPrefix("Photos access not granted"))
    }

    @Test func sidebarSectionsAndBadges() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b"), verdicts: ["a": dropV], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        let titles = m.sidebar.map { $0.items.map(\.title) }
        #expect(m.sidebar.map(\.title) == ["Cleanup", "Review"])
        #expect(titles == [["Overview"] + Passes.all.map(\.title) + ["Unsure"], ["Apply to Photos"]])
        // Nothing counted yet; Unsure is read at launch.
        #expect(
            m.sidebar.flatMap(\.items).allSatisfy { $0.badge == ($0.view == .unsure ? 0 : nil) && !$0.help.isEmpty })
        await m.refreshCounts()
        var badges: [String: Int?] {
            Dictionary(uniqueKeysWithValues: m.sidebar.flatMap(\.items).map { ($0.title, $0.badge) })
        }
        #expect(badges["All"] == nil && badges["Screenshots"] == 2)
        // A pass that found nothing says 0; an empty queue shows no badge.
        #expect(badges["Bursts"] == 0 && badges["Apply to Photos"] == .some(nil))
        await m.select(.pass("screenshots"))
        await m.confirmEverySection()
        #expect(badges["Apply to Photos"] == 2)
    }

    @Test func selectExtendAndMark() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b", "c", "d"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        let ids = m.displayed.map(\.id)
        m.click(ids[1])
        #expect(m.selected == [ids[1]] && m.anchor == ids[1])
        m.click(ids[3], extend: true)
        #expect(m.selected == Set(ids[1...3]) && m.anchor == ids[1])
        m.click(ids[0], toggle: true)  // ⌘ adds, again removes
        #expect(m.selected == Set(ids[0...3]))
        m.click(ids[0], toggle: true)
        #expect(m.selected == Set(ids[1...3]) && m.anchor == ids[0])
        m.click(ids[2])
        #expect(m.selected == [ids[2]])
        m.selectAll()
        #expect(m.selected == Set(ids))

        m.click(ids[1])
        m.click(ids[2], extend: true)
        m.markSelection(.delete)
        #expect(m.decisions[ids[1]] == .delete && m.decisions[ids[2]] == .delete && m.decisions[ids[0]] == .keep)
        #expect(m.touched == [ids[1], ids[2]])
        m.markSelection(.keep)
        #expect(m.decisions[ids[1]] == .keep && m.decisions[ids[2]] == .keep)
        m.mark([ids[3]], .delete)  // marking one photo
        #expect(m.decisions[ids[3]] == .delete && m.touched.contains(ids[3]))
    }

    @Test func markingOnePhotoKeepsItSelected() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b", "c"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        let ids = m.displayed.map(\.id)
        m.click(ids[0])
        m.togglePreview()
        m.markSelection(.delete)
        #expect(m.decisions[ids[0]] == .delete && m.selected == [ids[0]] && m.preview?.id == ids[0])
        m.markSelection(.unsure)
        #expect(m.decisions[ids[0]] == .unsure && m.selected == [ids[0]])
        m.click(ids[0])
        m.click(ids[1], toggle: true)
        m.markSelection(.keep)  // several selected: no move
        #expect(m.selected == [ids[0], ids[1]])
    }

    @Test func arrowKeysMoveTheSelection() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b", "c"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        let ids = m.displayed.map(\.id)
        m.moveSelection(by: 1)  // nothing selected: first
        #expect(m.selected == [ids[0]])
        m.moveSelection(by: 1)
        m.moveSelection(by: 5)  // clamped
        #expect(m.selected == [ids[2]] && m.anchor == ids[2])
        m.moveSelection(by: -1)
        #expect(m.selected == [ids[1]])
        m.clearSelection()
        m.moveSelection(by: -1)  // nothing selected: last
        #expect(m.selected == [ids[2]])
    }

    @Test func sectionsConfirmInPassesOnly() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b"), verdicts: ["a": dropV], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        #expect(m.canConfirm)
        await m.select(.deleted)
        #expect(!m.canConfirm)
    }

    @Test func previewOpensForOnePhotoAndClosesWithTheSelection() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b", "c"), verdicts: ["a": dropV], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        m.togglePreview()  // nothing selected
        #expect(!m.previewing && m.preview == nil)
        m.selectAll()
        m.togglePreview()  // several selected
        #expect(!m.previewing)
        let first = m.displayed[0].id
        m.click(first)
        m.togglePreview()
        #expect(m.previewing && m.preview?.id == first)
        #expect(m.preview?.badge == (m.decision(first) == .keep ? "✓ Keep" : "Remove"))
        #expect(m.preview?.reason == (m.photos.first { $0.id == first }?.verdict).map { "\($0.kind): \($0.reason)" })
        m.moveSelection(by: 1)  // arrows move the preview along
        #expect(m.previewing && m.preview?.id == m.displayed[1].id)
        m.togglePreview()
        #expect(!m.previewing)
        m.togglePreview()
        m.clearSelection()
        #expect(!m.previewing)
        m.click(first)
        m.togglePreview()
        await m.select(.pending)  // a tab change closes it
        #expect(!m.previewing)
    }

    @Test func selectionFollowsTheList() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b", "c"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        m.selectAll()
        m.markSelection(.delete)
        #expect(m.decisions.count == 3 && m.selected.count == 3)
        await m.select(.pass("screenshots"))  // a tab change clears it
        #expect(m.selected.isEmpty && m.anchor == nil)
        let ids = m.displayed.map(\.id)
        m.click(ids[0])
        m.click(ids[1], toggle: true)
        m.markSelection(.delete)
        await m.confirmEverySection()  // confirmed photos leave the selection
        await m.apply()
        #expect(m.selected.isEmpty && m.anchor == nil)

        await m.select(.pass("screenshots"))
        m.selectAll()
        #expect(m.selected == Set(m.displayed.map(\.id)))
        await m.select(.deleted)
        #expect(m.selected.isEmpty)
    }

    @Test func marksUndoAndRedo() async throws {
        let (c, lib) = try await makeCleanup(shots("a", "b", "c"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        m.undoManager.groupsByEvent = false  // no run loop here to close the groups
        await m.select(.pass("screenshots"))
        let ids = m.displayed.map(\.id)
        m.click(ids[0])
        m.click(ids[1], extend: true)
        m.markSelection(.delete)
        m.mark([ids[2]], .delete)
        #expect(m.decisions.values.allSatisfy { $0 == .delete } && m.touched.count == 3)

        m.undoManager.undo()  // that mark
        #expect(m.decisions[ids[2]] == .keep && !m.touched.contains(ids[2]))
        m.undoManager.undo()  // the selection mark
        #expect(m.decisions.values.allSatisfy { $0 == .keep } && m.touched.isEmpty)
        #expect(!m.undoManager.canUndo && m.undoManager.canRedo)
        m.undoManager.redo()
        #expect(m.decisions[ids[0]] == .delete && m.decisions[ids[1]] == .delete && m.touched == Set(ids[0...1]))

        m.mark(ids, .keep)
        #expect(m.undoManager.undoActionName == "Keep")
        m.undoManager.undo()
        #expect(m.decisions[ids[0]] == .delete && m.decisions[ids[2]] == .keep && m.touched == Set(ids[0...1]))

        // Confirm is undoable too: the photos come back from Pending. Apply is not.
        await m.confirmEverySection()
        #expect(m.pending.count == 3 && m.photos.isEmpty && lib.adds.withLock { $0 }.isEmpty)
        #expect(m.undoManager.undoActionName == ReviewModel.confirmLabel)
        m.undoManager.undo()
        #expect(m.pending.isEmpty && m.photos.count == 3)
        m.undoManager.redo()
        await m.apply()
        #expect(lib.adds.withLock { $0 }.count == 1 && lib.deletes.withLock { $0 }.count == 1 && !m.undoManager.canUndo)

        await m.select(.pass("screenshots"))
        m.mark([ids[2]], .delete)
        await m.select(.pending)  // another list: nothing to undo
        #expect(!m.undoManager.canUndo)
    }

    private func waiting() -> [Photo] {
        [
            Photo(uuid: "s", screenshot: true, albums: ["Screenshots - Delete Me"]),
            Photo(uuid: "u", albums: ["Paperwork - Delete Me"]),
            Photo(uuid: "k", albums: ["Screenshots - Keep"]),
            Photo(uuid: "n", screenshot: true),
        ]
    }

    @Test func deleteInPhotosDeletesOnlyDeleteMePhotos() async throws {
        let (c, lib) = try await makeCleanup(waiting(), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.deleted)
        #expect(m.canDeleteInPhotos && m.sidebar[1].items.map(\.view) == [.pending, .deleted])
        await m.deleteInPhotos()
        #expect(lib.deletes.withLock { $0 }.flatMap { $0 }.sorted() == ["s", "u"])
        #expect(m.deleted.isEmpty && m.displayed.isEmpty && !m.canDeleteInPhotos)
        #expect(m.summary == "0 in Delete Me albums")
        #expect(m.status?.hasPrefix("Deleted 2 photos.") == true && m.error == nil)
        await m.refreshCounts()
        #expect(m.deleted.isEmpty && m.sidebar[1].items.map(\.view) == [.pending])  // the old albums are empty
        #expect(await c.photos.map(\.uuid).sorted() == ["k", "n"])
    }

    @Test func deleteInPhotosSkipsPhotosMovedOutOfDeleteMe() async throws {
        let (c, lib) = try await makeCleanup(waiting(), judge: FakeJudge(off: "off"))
        lib.leftWaiting.withLock { $0 = ["u"] }
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.deleted)
        await m.deleteInPhotos()
        #expect(lib.deletes.withLock { $0 } == [["s"]])
        #expect(m.deleted.isEmpty && m.status?.hasSuffix(" 1 photo left Delete Me in Photos; not deleted.") == true)
        await m.refreshCounts()
        #expect(m.deleted.isEmpty)
        #expect(await c.photos.map(\.uuid).sorted() == ["k", "n", "u"])
    }

    @Test func cancelledDeleteDeletesNothing() async throws {
        let (c, lib) = try await makeCleanup(waiting(), judge: FakeJudge(off: "off"))
        lib.cancelsDelete.withLock { $0 = true }
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.deleted)
        await m.deleteInPhotos()
        #expect(Set(m.deleted.map(\.id)) == ["s", "u"] && m.canDeleteInPhotos)
        #expect(m.status == nil && m.error == nil)
        #expect(lib.deletes.withLock { $0 }.isEmpty)
    }

    @Test func deleteInPhotosDisabledWhenEmpty() async throws {
        let (c, lib) = try await makeCleanup([Photo(uuid: "n", screenshot: true)], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.deleted)
        #expect(!m.canDeleteInPhotos)
        await m.deleteInPhotos()
        #expect(lib.deletes.withLock { $0 }.isEmpty)
    }

    @Test func deletedListSurvivesRestart() async throws {
        let lib = [
            Photo(uuid: "s", screenshot: true, albums: ["Screenshots - Delete Me"]),
            Photo(uuid: "u", albums: ["Paperwork - Delete Me"]),
            Photo(uuid: "k", albums: ["Screenshots - Keep"]),
            Photo(uuid: "r", albums: ["Low Quality - Review Me", Passes.keepAlbum]),
            Photo(uuid: "n", screenshot: true),
        ]
        let (c, _) = try await makeCleanup(lib, judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.refreshCounts()
        #expect(badge(m, .deleted) == 2)
        await m.select(.deleted)
        #expect(Set(m.displayed.map(\.id)) == ["s", "u"])
        #expect(m.deletedAlbum == ["s": "Screenshots - Delete Me", "u": "Paperwork - Delete Me"])
        #expect(m.banner?.contains("“Paperwork - Delete Me” (1), “Screenshots - Delete Me” (1)") == true)
        #expect(m.summary == "2 in Delete Me albums" && m.deleteInPhotosLabel == "Delete 2 in Photos…" && !m.showsApply)
    }
}

@MainActor

@Suite struct ConfirmSectionTests {
    @Test func returnOnEachSectionFilesEveryPhoto() async throws {
        let month = 40 * 86400.0
        let clips = [
            Photo(uuid: "s", date: t0, isMovie: true, duration: 1),
            Photo(uuid: "a", date: t0 + month, isMovie: true, duration: 30),
            Photo(uuid: "b", date: t0 + 2 * month, isMovie: true, duration: 30),
        ]
        let (c, _) = try await makeCleanup(clips)
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("videos"))
        #expect(m.groups.count == 3 && m.summary == "3 photos · keeping 2 · removing 1")
        for n in (1...3).reversed() {
            #expect(m.focusPosition == "Month 1 of \(n)")
            await m.confirm()  // Return: the next month comes up
        }
        #expect(m.photos.isEmpty && m.showsEmptyState && m.emptyStateLabel == ReviewModel.emptyState)
        #expect(m.pending.mapValues(\.keep) == ["s": false, "a": true, "b": true])
        #expect(Set(m.pending.values.map(\.pass)) == ["videos"])
    }

    @Test func confirmFilesOnlyItsSection() async throws {
        let month = 40 * 86400.0
        let clips = [
            Photo(uuid: "a", date: t0, isMovie: true, duration: 30),
            Photo(uuid: "b", date: t0 + month, isMovie: true, duration: 30),
        ]
        let (c, _) = try await makeCleanup(clips)
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("videos"))
        let first = try #require(m.groups.first)
        await m.confirm(first)
        #expect(m.pending.mapValues(\.keep) == ["b": true] && m.photos.map(\.id) == ["a"])  // newest month first
    }

    @Test func unsureMovesToItsViewWhenItsSectionIsAccepted() async throws {
        let clips = [
            Photo(uuid: "s", date: t0, isMovie: true, duration: 1),
            Photo(uuid: "a", date: t0 + 1, isMovie: true, duration: 30),
            Photo(uuid: "b", date: t0 + 2, isMovie: true, duration: 30),
            Photo(uuid: "c", date: t0 + 3, isMovie: true, duration: 30),
        ]
        let (c, lib) = try await makeCleanup(clips)
        let dir = tempDir()
        let m = ReviewModel(cleanup: c, dir: dir, defaults: freshDefaults())
        m.undoManager.groupsByEvent = false  // no run loop here to close the groups
        await m.select(.pass("videos"))
        m.mark(["b", "c"], .unsure)
        #expect(m.summary == "4 photos · keeping 1 · removing 1 · 2 unsure")
        m.click("b")
        m.togglePreview()
        #expect(m.preview?.badge == "? Unsure" && m.inspectorInfo()?.target == nil)
        await m.confirm(m.groups[0])
        #expect(m.pending == ["s": Pending(pass: "videos", keep: false), "a": Pending(pass: "videos", keep: true)])
        #expect(m.unsure == ["b": "videos", "c": "videos"] && loadUnsure(dir: dir) == m.unsure)
        #expect(m.photos.isEmpty && m.showsEmptyState && badge(m, .unsure) == 2)
        m.undoManager.undo()  // one undo takes back the Pending and the Unsure moves
        #expect(m.unsure.isEmpty && m.pending.isEmpty && m.photos.count == 4)
        m.undoManager.redo()

        await m.select(.pass("videos"))
        #expect(m.photos.isEmpty)  // held out of the pass
        await m.select(.unsure)
        #expect(m.groups.map(\.best) == ["videos"] && m.decisions == ["b": .unsure, "c": .unsure])
        #expect(m.header(m.groups[0]) == "Videos · 2" && m.focusPosition == nil && m.canMark)
        await m.confirm(m.groups[0])  // only Unsure: nothing is filed, and the status bar says why
        #expect(m.photos.count == 2 && m.status == ReviewModel.nothingToConfirm)
        m.click("b")
        #expect(m.keepKeyLabel == "Keep")
        await m.keepKey()  // K marks the selection here; nothing is accepted
        #expect(m.decisions["b"] == .keep && m.inspectorInfo()?.target == "→ \(Passes.keepAlbum)")
        m.mark(["c"], .delete)
        await m.confirm(m.groups[0])
        #expect(m.unsure.isEmpty && m.photos.isEmpty && m.emptyStateLabel == ReviewModel.nothingUnsure)
        #expect(m.pending["b"] == Pending(pass: "videos", keep: true) && m.pending["c"]?.keep == false)
        await m.apply()
        #expect(
            lib.adds.withLock { $0 }.map { "\($0.album) \($0.uuids.sorted())" } == [
                "\(Passes.keepAlbum) [\"a\", \"b\"]"
            ])
        #expect(lib.deletes.withLock { $0 }.flatMap { $0 }.sorted() == ["c", "s"])
    }

    @Test func unsureSurvivesARelaunchUntilItsPhotoIsGone() async throws {
        let dir = tempDir()
        try saveUnsure(["a": "screenshots", "gone": "videos"], dir: dir)
        let (c, _) = try await makeCleanup(shots("a", "b"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: dir)
        await m.refreshCounts()  // "gone" is no longer in the library
        #expect(m.unsure == ["a": "screenshots"] && loadUnsure(dir: dir) == m.unsure)
        await m.select(.pass("screenshots"))
        #expect(m.photos.map(\.id) == ["b"])
        await m.select(.unsure)
        #expect(m.photos.map(\.id) == ["a"] && m.header(m.groups[0]) == "Screenshots · 1")
    }

    @Test func overviewCountsWhatIsLeftAndStartsAtTheFirstPassWithPhotos() async throws {
        let (c, _) = try await makeCleanup(
            shots("a", "b") + [Photo(uuid: "v", isMovie: true, duration: 1)], verdicts: ["a": dropV],
            judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        #expect(m.view == .overview && m.overviewHeadline == "Checking your library…" && !m.canMark)
        await m.refreshCounts()
        #expect(m.overviewHeadline == "3 photos to review" && m.summary == m.overviewHeadline)
        #expect(m.overviewRows.map(\.title) == Passes.all.map(\.title) + ["Unsure"])
        #expect(m.overviewRows.first?.count == 2 && m.nextToReview == .pass("screenshots"))
        #expect(m.overviewNotes.isEmpty)
        await m.select(.pass("videos"))
        #expect(m.nextToReview == .pass("screenshots"))  // after the open pass, wrapping round
        await m.select(.pass("screenshots"))
        await m.confirmEverySection()
        await m.refreshCounts()
        // Paperwork and the passes at 0 are skipped.
        #expect(m.nextToReview == .pass("videos") && m.continueLabel == "Continue to Videos (1)")
        #expect(m.overviewHeadline == "1 photo to review")
        #expect(
            m.overviewNotes == [
                "2 accepted, not in Photos yet: Apply to Photos… deletes the Remove ones, after macOS asks, and keeps the rest."
            ])
        await m.apply()
        await m.select(.overview)
        #expect(m.overviewNotes.isEmpty)  // applied: deleted and kept, nothing waits
        await m.select(.pass("videos"))
        m.mark(["v"], .unsure)
        await m.confirmEverySection()
        await m.refreshCounts()
        #expect(m.nextToReview == .unsure && m.overviewRows.last?.count == 1)
        await m.select(.unsure)
        m.mark(["v"], .keep)
        await m.confirmEverySection()
        await m.refreshCounts()
        #expect(m.nextToReview == nil && m.overviewHeadline == ReviewModel.completeLabel)
    }

    @Test func aCleanupRunShowsEachPassFillingAndEndsWhenYouPickAView() async throws {
        let photos = [
            Photo(uuid: "a", date: t0, screenshot: true), Photo(uuid: "b", date: t0 + 40 * 86_400, screenshot: true),
            Photo(uuid: "v", isMovie: true, duration: 1),
        ]
        let (c, _) = try await makeCleanup(photos, judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir(), defaults: freshDefaults())
        m.period = .month
        await m.refreshCounts()
        #expect(m.runSteps.isEmpty)
        await m.advance()  // Start Cleanup
        #expect(m.view == .pass("screenshots") && m.runSteps.map(\.title) == Passes.all.map(\.title) + ["Unsure"])
        let progress = { (v: ReviewView) in m.runSteps.first { $0.view == v }?.progress }
        #expect(progress(.pass("screenshots")) == 0 && progress(.pass("bursts")) == 1 && progress(.pass("videos")) == 0)
        #expect(progress(.unsure) == 0)  // empty, but not done while passes have photos
        #expect(m.runLabel == "Cleanup, Screenshots, step 1 of \(Passes.all.count + 1)")
        #expect(m.runProgress == 0)  // passes empty from the start don't count
        await m.confirm(m.groups[0])
        #expect(progress(.pass("screenshots")) == 0.5)  // one of two months accepted
        #expect(abs(m.runProgress - 0.5 / 3) < 1e-9)  // Screenshots, Videos and Unsure count
        await m.confirm(m.groups[0])
        await m.refreshCounts()
        #expect(progress(.pass("screenshots")) == 1)
        await m.advance()  // Continue
        #expect(m.view == .pass("videos") && progress(.pass("screenshots")) == 1 && progress(.pass("videos")) == 0)
        await m.select(.pass("screenshots"))  // chosen in the sidebar: no run
        #expect(m.runSteps.isEmpty && m.runLabel.isEmpty)
    }

    @Test func cleanupIsCompleteWhenEveryPassAndUnsureAreEmpty() async throws {
        let (c, _) = try await makeCleanup(shots("a"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.refreshCounts()
        await m.select(.pass("screenshots"))
        #expect(!m.cleanupComplete)
        m.mark(["a"], .unsure)
        await m.confirm(m.groups[0])
        await m.refreshCounts()
        #expect(!m.cleanupComplete && m.emptyStateLabel == ReviewModel.emptyState)  // a waits in Unsure
        await m.select(.unsure)
        m.mark(["a"], .keep)
        await m.confirm(m.groups[0])
        await m.refreshCounts()
        #expect(m.cleanupComplete && m.emptyStateLabel == ReviewModel.completeLabel)
    }

    @Test func headerCountsAndLabels() async throws {
        let (c, _) = try await makeCleanup([Photo(uuid: "a", screenshot: true)], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        #expect(m.summary == "1 photo · keeping 1 · removing 0" && m.showsHeader && m.windowSubtitle == m.summary)
        #expect(m.windowTitle == "Screenshots")
        m.mark(["a"], .delete)
        #expect(m.summary == "1 photo · keeping 0 · removing 1")
    }

    @Test func marksSurviveSwitchingViews() async throws {
        let (c, _) = try await makeCleanup(shots("a", "b", "c"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        m.mark(["a"], .delete)
        m.mark(["b"], .keep)
        await m.select(.pass("videos"))
        await m.select(.pass("screenshots"))
        #expect(m.decisions == ["a": .delete, "b": .keep, "c": .keep] && m.touched == ["a", "b"])
        #expect(m.summary == "3 photos · keeping 2 · removing 1")
        await m.confirm(m.groups[0])  // confirmed photos aren't restored as marks later
        await m.select(.pending)
        await m.select(.pass("screenshots"))
        #expect(m.photos.isEmpty && m.touched.isEmpty)
    }
}

@Suite struct BurstHeaderTests {
    let us = Locale(identifier: "en_US")
    let utc = TimeZone(identifier: "UTC")!

    @Test func date() {
        let g = BurstGroup(photos: dated(["b": 60, "a": 0, "c": 120]), best: "a")
        #expect(g.dateLabel(locale: us, timeZone: utc) == "Jan 1, 2024")
    }

    @Test func timeZoneShiftsTheDay() {
        let g = BurstGroup(photos: dated(["a": 0, "b": 1]), best: "a")
        let la = TimeZone(identifier: "America/Los_Angeles")!
        #expect(g.dateLabel(locale: us, timeZone: la) == "Dec 31, 2023")
    }

    @Test func undated() {
        #expect(BurstGroup(photos: [Photo(uuid: "a")], best: "a").dateLabel(locale: us, timeZone: utc) == nil)
    }
}

@MainActor
@Suite struct InspectorTests {
    @Test func showInPhotosNeedsExactlyOneSelected() async throws {
        let (c, _) = try await makeCleanup(
            [Photo(uuid: "a", screenshot: true), Photo(uuid: "b", screenshot: true)], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        #expect(!m.canShowInPhotos)
        m.selectAll()
        #expect(!m.canShowInPhotos)
        m.click("a")
        #expect(m.canShowInPhotos)
        var script = ""
        await m.showInPhotos { script = $0 }
        #expect(script.contains("\"a/L0/001\""))
        await m.showInPhotos { _ in throw CocoaError(.fileNoSuchFile) }
        #expect(m.status != nil)
    }

    @Test func infoFollowsSelection() async throws {
        let when = Date(timeIntervalSince1970: 0)
        let photos = [
            Photo(uuid: "a", date: when, screenshot: true), Photo(uuid: "b", screenshot: true),
        ]
        let (c, _) = try await makeCleanup(photos, verdicts: ["a": dropV], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        #expect(m.inspectorInfo() == nil && m.inspectorPlaceholder == "No photo selected")
        m.click("a")
        m.click("b", toggle: true)
        #expect(m.inspectorInfo() == nil && m.inspectorPlaceholder == "2 photos selected")

        m.click("a")
        let utc = TimeZone(identifier: "UTC")!
        let i = try #require(m.inspectorInfo(locale: Locale(identifier: "en_US"), timeZone: utc))
        #expect(i.date.hasPrefix("January 1, 1970") && i.kind == "Screenshot")
        #expect(i.verdict == nil && i.albums == "In no album")  // the Why section says it
        #expect(m.why == ReviewModel.Why(id: "a", lines: [no("Apple Intelligence suggests removing it: r")]))
        #expect(i.target == "→ Recently Deleted, on Apply" && i.decision == .delete)

        m.click("b")  // unjudged: Confirm files it in Keep
        let j = try #require(m.inspectorInfo())
        #expect(j.albums == "In no album" && j.verdict == nil && j.decision == .keep)
        #expect(j.target == "→ \(Passes.keepAlbum)")
        #expect(m.inspectorToggleLabel == "Show Info")
        m.showsInspector = true
        #expect(m.inspectorToggleLabel == "Hide Info")
    }

    @Test func accessibilityLabelReadsKindDateAndMark() async throws {
        let photos = [
            Photo(uuid: "a", date: Date(timeIntervalSince1970: 0), screenshot: true),
            Photo(uuid: "v", isMovie: true, duration: 5), Photo(uuid: "d", albums: ["All - Delete Me"]),
        ]
        let (c, _) = try await makeCleanup(photos, verdicts: ["a": dropV], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        let en = Locale(identifier: "en_US")
        let utc = TimeZone(identifier: "UTC")!
        func label(_ id: String) -> String {
            m.accessibilityLabel(m.photos.first { $0.id == id }!, locale: en, timeZone: utc)
        }
        await m.select(.pass("screenshots"))
        #expect(
            label("a").hasPrefix("Screenshot, January 1, 1970") && label("a").hasSuffix(", marked Remove, promo: r"))
        await m.select(.pass("videos"))
        #expect(label("v") == "Video, 0:05, Unknown date, marked Keep")
        await m.refreshCounts()
        await m.select(.deleted)  // left in an old Delete Me album
        let d = try #require(m.deleted.first)
        #expect(m.accessibilityLabel(PassPhoto(photo: d), locale: en, timeZone: utc).hasSuffix(", in Delete Me"))
    }

    @Test func pendingFromAllStillApplies() async throws {
        let dir = tempDir()
        try savePending(["a": (Passes.allKey, false)], dir: dir)  // confirmed in All before it was removed
        let (c, lib) = try await makeCleanup(shots("a"), judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: dir)
        #expect(m.section(m.pending["a"]!) == "All: Delete")
        await m.apply()
        #expect(lib.deletes.withLock { $0 } == [["a"]] && m.pending.isEmpty)
    }

    @Test func sectionsMoveMonthToMonth() async throws {
        func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
        let photos = [
            Photo(uuid: "a", date: at("2026-10-20T12:00:00Z")), Photo(uuid: "b", date: at("2026-10-15T12:00:00Z")),
            Photo(uuid: "c", date: at("2026-08-05T12:00:00Z")), Photo(uuid: "d", date: at("2024-03-05T12:00:00Z")),
        ]
        let (c, _) = try await makeCleanup(
            photos, vision: Dictionary(uniqueKeysWithValues: photos.map { ($0.uuid, vr(-0.9)) }))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("low-quality"))
        let firsts = m.groups.map { $0.photos[0].id }
        #expect(m.canMoveSection && firsts.count == 3)
        m.moveSection(by: 1)  // nothing selected: the first section
        #expect(m.selected == [firsts[0]])
        m.click(m.groups[0].photos[1].id)  // from inside a section
        m.moveSection(by: 1)
        #expect(m.selected == [firsts[1]])
        // The grid puts this section's header on top.
        #expect(m.sectionJump?.key == m.groups[1].best && m.sectionJump?.photo == firsts[1])
        m.moveSection(by: 5)  // clamped
        #expect(m.anchor == firsts[2])
        m.moveSection(by: -1)
        #expect(m.anchor == firsts[1])
        await m.select(.deleted)
        #expect(!m.canMoveSection)
    }

    @Test func monthSections() async throws {
        let utc = TimeZone(identifier: "UTC")!
        let en = Locale(identifier: "en_US")
        func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
        let photos = [
            Photo(uuid: "u"), Photo(uuid: "a", date: at("2026-10-20T12:00:00Z")),
            Photo(uuid: "b", date: at("2026-10-15T12:00:00Z")), Photo(uuid: "c", date: at("2024-03-05T12:00:00Z")),
        ]
        let (c, _) = try await makeCleanup(
            photos, vision: Dictionary(uniqueKeysWithValues: photos.map { ($0.uuid, vr(-0.9)) }))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("low-quality"))
        #expect(m.groups.count == 3)

        m.mark(["a"], .keep)
        m.mark(["u"], .unsure)
        let gs = Period.month.sections(photos, timeZone: utc)
        #expect(gs.map(\.best) == ["2026-10", "2024-03", "unknown"])
        #expect(
            gs.map { m.header($0, locale: en, timeZone: utc) } == [
                "October 2026 · 2 · keeping 1 · removing 1", "March 2024 · 1 · keeping 0 · removing 1",
                "Unknown date · 1 · keeping 0 · removing 0 · 1 unsure",
            ])
        #expect(m.photos.map(\.id) == m.groups.flatMap(\.photos).map(\.id))  // arrow order is the display order

    }

    @Test func autoSplitsByTheFinestPeriodWithAtMost25Sections() async throws {
        let utc = TimeZone(identifier: "UTC")!
        let en = Locale(identifier: "en_US")
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = utc
        func months(_ n: Int) -> [Date] {
            (0..<n).map { cal.date(from: DateComponents(year: 2000, month: 1 + $0, day: 15))! }
        }
        #expect(Period.auto.resolved(months(25), timeZone: utc) == .month)
        #expect(Period.auto.resolved(months(26), timeZone: utc) == .quarter)
        #expect(Period.auto.resolved(months(75), timeZone: utc) == .quarter)  // 25 quarters
        #expect(Period.auto.resolved(months(76), timeZone: utc) == .year)
        #expect(Period.month.resolved(months(76), timeZone: utc) == .month)

        let photos = months(14).enumerated().map { Photo(uuid: "p\($0)", date: $1) } + [Photo(uuid: "u")]
        let q = Period.quarter.sections(photos, timeZone: utc)
        #expect(q.map(\.best) == ["2001-Q1", "2000-Q4", "2000-Q3", "2000-Q2", "2000-Q1", "unknown"])
        #expect(q[0].photos.map(\.uuid) == ["p12", "p13"])  // the order given holds within a section
        let y = Period.year.sections(photos, timeZone: utc)
        #expect(y.map(\.best) == ["2001", "2000", "unknown"] && y[1].photos.count == 12)

        let m = ReviewModel(cleanup: try await makeCleanup([]).0, dir: tempDir())
        #expect(m.header(q[0], locale: en, timeZone: utc) == "Q1 2001 · 2")
        #expect(m.header(y[1], locale: en, timeZone: utc) == "2000 · 12")
    }

    @Test func changingSectionsRegroupsTheOpenPassInItsOwnOrder() async throws {
        func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
        let photos = [
            Photo(uuid: "p1", date: at("2026-10-20T12:00:00Z")), Photo(uuid: "p2", date: at("2026-08-05T12:00:00Z")),
            Photo(uuid: "p3", date: at("2026-07-01T12:00:00Z")), Photo(uuid: "p4", date: at("2024-03-05T12:00:00Z")),
        ]
        let (c, _) = try await makeCleanup(
            photos, vision: ["p1": vr(-0.9), "p2": vr(-0.95), "p3": vr(-0.99), "p4": vr(-0.8)])
        let m = ReviewModel(cleanup: c, dir: tempDir(), defaults: freshDefaults())
        m.undoManager.groupsByEvent = false
        await m.select(.pass("low-quality"))
        #expect(m.groups.count == 4 && m.focusPosition == "Month 1 of 4")

        m.period = .quarter
        #expect(m.groups.map { $0.photos.map(\.id) } == [["p1"], ["p3", "p2"], ["p4"]])  // worst first
        #expect(m.photos.map(\.id) == ["p1", "p3", "p2", "p4"])
        #expect(m.focusPosition == "Quarter 1 of 3" && m.confirmHelp(m.groups[1]) == "Accept this quarter")
        m.period = .year
        #expect(m.groups.map { $0.photos.map(\.id) } == [["p3", "p2", "p1"], ["p4"]])
        #expect(m.focusPosition == "Year 1 of 2")

        await m.confirm(m.groups[0])
        m.period = .month
        m.undoManager.undo()  // the photos come back in the sections now set
        #expect(m.groups.map { $0.photos.map(\.id) } == [["p1"], ["p2"], ["p3"], ["p4"]])
    }

    @Test func thePassMenuSplitsOnlyThatPassUntilQuit() async throws {
        func at(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }
        let photos = [
            Photo(uuid: "p1", date: at("2026-10-20T12:00:00Z")), Photo(uuid: "p2", date: at("2026-08-05T12:00:00Z")),
            Photo(uuid: "p3", date: at("2026-07-01T12:00:00Z")), Photo(uuid: "p4", date: at("2024-03-05T12:00:00Z")),
            Photo(uuid: "s1", date: at("2026-10-20T12:00:00Z"), screenshot: true),
            Photo(uuid: "s2", date: at("2026-08-05T12:00:00Z"), screenshot: true),
        ]
        let (c, _) = try await makeCleanup(
            photos, vision: ["p1": vr(-0.9), "p2": vr(-0.95), "p3": vr(-0.99), "p4": vr(-0.8)],
            judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir(), defaults: freshDefaults())
        await m.select(.pass("low-quality"))
        #expect(m.sectionChoice == .auto && m.groups.count == 4)
        m.click("p2")
        m.mark(["p2"], .keep)

        m.sectionChoice = .year
        #expect(m.focusPosition == "Year 1 of 2" && m.currentGroup?.photos.map(\.id).contains("p2") == true)
        #expect(m.decisions["p2"] == .keep)
        m.period = .quarter  // Settings: the pass keeps its own
        #expect(m.groups.count == 2)

        await m.select(.pass("screenshots"))
        #expect(m.sectionChoice == .quarter && m.groups.count == 2)  // follows Settings
        await m.select(.pass("low-quality"))
        #expect(m.sectionChoice == .year && m.groups.count == 2)

        await m.select(.pass("bursts"))
        #expect(m.sectionChoice == nil)
        m.sectionChoice = .month
        await m.select(.unsure)
        #expect(m.sectionChoice == nil)
        await m.select(.pass("screenshots"))
        #expect(m.sectionChoice == .quarter)

        await m.select(.pass("low-quality"))
        m.sectionChoice = .month
        await m.refresh()
        #expect(m.groups.count == 4)
    }

    @Test func theAutoItemNamesItsPick() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        func shots(_ n: Int, every months: Int) -> [Photo] {
            (0..<n).map {
                Photo(
                    uuid: "s\($0)", date: cal.date(from: DateComponents(year: 2000, month: 1 + $0 * months, day: 15)),
                    screenshot: true)
            }
        }
        for (ps, pick) in [(shots(30, every: 1), "Auto (Quarter)"), (shots(30, every: 3), "Auto (Year)")] {
            let (c, _) = try await makeCleanup(ps, vision: [:], judge: FakeJudge(off: "off"))
            let m = ReviewModel(cleanup: c, dir: tempDir(), defaults: freshDefaults())
            await m.refreshCounts()
            await m.select(.pass("screenshots"))
            m.sectionChoice = .month
            #expect(m.sectionLabel(.auto) == pick && m.sectionLabel(.month) == "Month")
        }
    }

    @Test func theOverviewPointsToSectionsWhenAutoSplitsCoarserThanMonths() async throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = .current
        let shots = (0..<30).map {
            Photo(
                uuid: "s\($0)", date: cal.date(from: DateComponents(year: 2020, month: 1 + $0, day: 15)),
                screenshot: true)
        }
        let few = [Photo(uuid: "v", date: t0, isMovie: true)]
        let (c, _) = try await makeCleanup(shots + few, vision: [:], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir(), defaults: freshDefaults())
        await m.refreshCounts()
        #expect(m.autoPeriods["screenshots"] == .quarter && m.autoPeriods["videos"] == .month)
        #expect(m.overviewNotes.contains(ReviewModel.sectionsNote))
        await m.select(.pass("screenshots"))
        m.sectionChoice = .month  // the coarse pass, set by hand: no note
        #expect(!m.overviewNotes.contains(ReviewModel.sectionsNote))
        m.sectionChoice = .auto
        m.period = .month
        #expect(m.overviewNotes.contains(ReviewModel.sectionsNote))  // the pass is still on Auto
        m.sectionChoice = .month
        #expect(!m.overviewNotes.contains(ReviewModel.sectionsNote))

        let (small, _) = try await makeCleanup(few, vision: [:])
        let n = ReviewModel(cleanup: small, dir: tempDir(), defaults: freshDefaults())
        await n.refreshCounts()
        #expect(!n.overviewNotes.contains(ReviewModel.sectionsNote))  // Auto stayed by month
    }
}

@MainActor
private func badge(_ m: ReviewModel, _ v: ReviewView) -> Int? {
    m.sidebar.flatMap(\.items).first { $0.view == v }?.badge
}

@MainActor @Test func sidebarShowsTheVisionRunOnPassesWaitingForIt() async throws {
    let photos = [Photo(uuid: "a", date: t0), Photo(uuid: "b", date: t0 + 5), Photo(uuid: "s", screenshot: true)]
    let lib = FakeLibrary(photos, vision: ["a": vr(0.5, [0]), "b": vr(0.5, [0])])
    lib.gate.close()
    let (c, _) = try await makeCleanup(photos, judge: FakeJudge(off: "off"), library: lib)
    await c.startVision(photos.filter { !$0.screenshot })
    let m = ReviewModel(cleanup: c, dir: tempDir())
    await m.refreshCounts()
    func row(_ title: String) -> ReviewModel.SidebarItem? {
        m.sidebar.flatMap(\.items).first { $0.title == title }
    }
    for pass in ["Paperwork", "Bursts", "Similar", "Low Quality"] { #expect(row(pass)?.progress == 0, "\(pass)") }
    #expect(row("Screenshots")?.progress == nil)  // needs no Vision: its badge shows
    #expect(row("Screenshots")?.badge == 1)

    lib.gate.open()
    await settle(c)
    await m.refreshPassCounts()
    #expect(row("Bursts")?.progress == nil)
    #expect(row("Bursts")?.badge == 2)
}

@MainActor @Test func sidebarRingNamesItsJobOnTheQueuedPassOnly() async throws {
    let photos = [Photo(uuid: "p", date: t0), Photo(uuid: "s", screenshot: true)]
    let lib = FakeLibrary(photos, vision: ["p": vr(0.5, utility: true, [0])])
    lib.gate.close()
    let judge = FakeJudge(["s": Verdict(keep: false, kind: "notes", reason: "")])
    judge.gate.close()
    let (c, _) = try await makeCleanup(photos, judge: judge, library: lib)
    await c.startVision([photos[0]])
    let m = ReviewModel(cleanup: c, dir: tempDir())
    func row(_ title: String) -> ReviewModel.SidebarItem? { m.sidebar.flatMap(\.items).first { $0.title == title } }

    await m.select(.pass("screenshots"))  // queues s for a verdict
    await m.refreshPassCounts()
    #expect(m.jobsRunning)
    #expect(row("Paperwork")?.help == m.passNote("paperwork") + "\nAnalysing photos on this Mac: 0 of 1")
    #expect(row("Screenshots")?.progress == 0)
    #expect(row("Screenshots")?.help == m.passNote("screenshots") + "\nChecking photos with Apple Intelligence: 0 of 1")

    lib.gate.open()  // Vision done: Paperwork's utility photo joins the verdict queue without its pass open
    for _ in 0..<500 where await c.visionRunning { try? await Task.sleep(for: .milliseconds(10)) }
    await m.refreshPassCounts()
    #expect(row("Paperwork")?.progress == 0)
    #expect(row("Paperwork")?.help == m.passNote("paperwork") + "\nChecking photos with Apple Intelligence: 0 of 2")
    #expect(row("Screenshots")?.progress == 0)

    judge.gate.open()
    await settle(c)
    await m.refreshPassCounts()
    #expect(!m.jobsRunning)
    #expect(
        row("Screenshots")?.progress == nil
            && row("Screenshots")?.help == m.passNote("screenshots"))
}

@Test func tilesSayLivePhotoAndScreenRecording() {
    let photos = [
        Photo(uuid: "live", live: true), Photo(uuid: "plain"),
        Photo(uuid: "rec", isMovie: true, duration: 30, screenRecording: true),
    ]
    #expect(photos.map(\.kindTag) == ["Live", nil, "Screen recording"])
    #expect(photos.map(\.kindLabel) == ["Live Photo", "Photo", "Screen recording"])
}

@MainActor @Test func passesExplainTheirMarksInPlainWords() async throws {
    let (c, _) = try await makeCleanup([], keepAlbumPhotos: false)
    let m = ReviewModel(cleanup: c, dir: tempDir())
    await m.select(.unsure)
    #expect(m.passCaption == nil)  // Unsure has no caption
    await m.select(.pass("videos"))
    #expect(
        m.passCaption
            == "We recommend removing clips under 2 seconds, which are usually accidental, and keeping the rest."
    )
    #expect(
        m.captionHelp
            == "Your videos, longest first. Clips under 2 seconds are marked Remove: they are usually accidental. Favorites are never suggested."
    )
    let (c2, _) = try await makeCleanup([])
    let m2 = ReviewModel(cleanup: c2, dir: tempDir())
    #expect(m2.passNote("bursts").hasSuffix("Favorites and photos in your albums are never suggested."))
    #expect(m2.sidebar.flatMap(\.items).first { $0.title == "Bursts" }?.help == m2.passNote("bursts"))
}

@MainActor @Test func zoomStepsThroughTheSizesAndStopsAtBothEnds() async throws {
    let (c, _) = try await makeCleanup([])
    let m = ReviewModel(cleanup: c, dir: tempDir())
    #expect(m.cellSize == 120 && m.canZoomIn && m.canZoomOut)
    m.zoomOut()
    #expect(m.cellSize == 80 && !m.canZoomOut)
    m.zoomOut()
    #expect(m.cellSize == 80)
    for _ in 0..<5 { m.zoomIn() }
    #expect(m.cellSize == 260 && !m.canZoomIn)
    m.zoom = 99  // a stale saved value
    #expect(m.cellSize == 260)

    #expect(m.aspectToggleLabel == "Show Whole Photos")
    m.aspectFit = true
    #expect(m.aspectToggleLabel == "Show Square Photos")
}

@MainActor @Test func subtitleCountsHaveThousandsSeparators() async throws {
    let clips = (0..<1200).map {
        Photo(uuid: "v\($0)", date: t0 + Double($0), isMovie: true, duration: $0 < 1001 ? 1 : 30)
    }
    let (c, _) = try await makeCleanup(clips)
    let m = ReviewModel(cleanup: c, dir: tempDir())
    await m.select(.pass("videos"))
    #expect(m.summary == "\(1200.formatted()) photos · keeping \(199.formatted()) · removing \(1001.formatted())")
    #expect(m.summary.contains(1200.formatted()) && 1200.formatted() != "1200")  // the separator shows
}

@MainActor
@Suite struct ConfirmTests {
    /// Two bursts a day apart: x, y (★), z and p, q (★).
    private func twoBursts(dir: URL = tempDir()) async throws -> (ReviewModel, FakeLibrary, Cleanup) {
        let photos = dated(["x": 0, "y": 1, "z": 2, "p": 86_400, "q": 86_401])
        let (c, lib) = try await makeCleanup(
            photos, vision: ["x": vr(0.1), "y": vr(0.9), "z": vr(0.2), "p": vr(0.1), "q": vr(0.8)])
        let m = ReviewModel(cleanup: c, dir: dir, defaults: freshDefaults())
        await m.select(.pass("bursts"))
        return (m, lib, c)
    }

    private func sent(_ lib: FakeLibrary) -> [String: Set<String>] {
        Dictionary(lib.adds.withLock { $0 }.map { ($0.album, Set($0.uuids)) }, uniquingKeysWith: { $0.union($1) })
    }

    @Test func theBestPhotoLeadsItsGroup() async throws {
        let (m, _, _) = try await twoBursts()
        #expect(m.groups.map { $0.photos.map(\.id) }.sorted { $0[0] < $1[0] } == [["q", "p"], ["y", "x", "z"]])
        #expect(m.photos.map(\.id) == m.groups.flatMap(\.photos).map(\.id))  // arrow order is the display order
    }

    @Test func confirmMovesTheGroupToPendingWithoutTouchingPhotos() async throws {
        let (m, lib, _) = try await twoBursts()
        let (first, second) = (m.groups[0], m.groups[1])
        m.click(first.photos[0].id)
        await m.confirm()
        #expect(lib.adds.withLock { $0 }.isEmpty)
        #expect(m.groups.map(\.best) == [second.best] && m.anchor == second.photos[0].id)
        let best = first.photos[0].id
        #expect(m.pending[best] == Pending(pass: "bursts", keep: true) && m.pending.count == first.photos.count)
        #expect(m.applyButtonLabel == "Apply to Photos…")
        #expect(!m.showsApply)

        m.undoManager.undo()
        #expect(m.groups.count == 2 && m.pending.isEmpty && m.decision(best) == .keep)
        m.undoManager.redo()
        #expect(m.groups.count == 1 && m.pending.count == first.photos.count)
    }

    @Test func applyFilesEveryPendingPhotoAndEmptiesPending() async throws {
        let (m, lib, _) = try await twoBursts()
        let g = m.groups[0]
        await m.confirm(g)
        let ids = g.photos.map(\.id)
        try #require(ids.count == 2)
        await m.askApply()
        #expect(m.confirmingApply)
        #expect(
            m.applyPreview == [
                "Ready to delete", "Bursts: 1", "Total: 1 photo",
                "1 photo to keep, in “Photos Cleanup - Keep”", ReviewModel.applyDeleteNote,
                "No export is set up, so Photos holds the only copy. Run Export first to keep one.",
            ])
        #expect(m.applyOffersExport)
        await m.apply()
        #expect(!m.applyOffersExport)
        #expect(Set(lib.deletes.withLock { $0 }.flatMap { $0 }) == Set(ids.dropFirst()))
        #expect(sent(lib) == [Passes.keepAlbum: [ids[0]]])
        #expect(m.pending.isEmpty && !m.undoManager.canUndo && m.deleted.isEmpty)
        #expect(
            m.status
                == "Deleted 1 photo. Photos keeps them in Recently Deleted for 30 days. Kept 1 photo in “Photos Cleanup - Keep”."
        )
    }

    @Test func aCancelledApplyKeepsEverythingPending() async throws {
        let (m, lib, _) = try await twoBursts()
        let g = m.groups[0]
        await m.confirm(g)
        lib.cancelsDelete.withLock { $0 = true }
        await m.apply()
        #expect(m.pending.count == g.photos.count && lib.adds.withLock { $0 }.isEmpty)
        #expect(m.status == "Nothing applied: the deletion was cancelled.")
    }

    @Test func pendingSurvivesRelaunchAndStaysOutOfThePass() async throws {
        let dir = tempDir()
        let (m, _, c) = try await twoBursts(dir: dir)
        let g = m.groups[0]
        await m.confirm(g)
        let again = ReviewModel(cleanup: c, dir: dir, defaults: freshDefaults())
        await again.select(.pass("bursts"))
        #expect(again.pending.count == g.photos.count && again.groups.map(\.best) == [m.groups[0].best])
        await again.select(.pending)
        #expect(again.pendingGroups.flatMap(\.photos).count == g.photos.count)
        again.click(g.photos[0].id)
        again.sendBack()
        #expect(again.pending.count == g.photos.count - 1 && loadPending(dir: dir).count == g.photos.count - 1)
        again.selectAll()
        #expect(again.deleteKeyLabel == ReviewModel.sendBackLabel && again.canDeleteKey)
        again.deleteKey()  // ⌫ sends back; a burst needs two shots to come back as a group
        #expect(again.pending.isEmpty)
        await again.select(.pass("bursts"))
        #expect(Set(again.photos.map(\.id)).isSuperset(of: g.photos.map(\.id)))  // back to review
    }

    @Test func cancelAllSendsEveryAcceptedPhotoBackWhateverIsSelected() async throws {
        let (m, _, _) = try await twoBursts()
        m.undoManager.groupsByEvent = false
        let g = m.groups[0]
        #expect(!m.canCancelAll)
        await m.confirm(g)
        await m.select(.pending)
        #expect(m.selected.isEmpty && !m.canSendBack && m.canCancelAll)
        #expect(m.cancelAllTitle == "Cancel \(g.photos.count) photos accepted?")
        m.askCancelAll()
        #expect(m.confirmingCancelAll && m.pending.count == g.photos.count)
        m.cancelAll()
        #expect(m.pending.isEmpty && !m.canCancelAll)
        m.undoManager.undo()
        #expect(m.pending.count == g.photos.count)
    }

    @Test func aNumberPicksTheBestWithoutConfirming() async throws {
        let (m, _, _) = try await twoBursts()
        m.undoManager.groupsByEvent = false
        let g = try #require(m.groups.first { $0.photos.count == 3 })
        let other = try #require(m.groups.first { $0.photos.count == 2 })
        let before = other.photos.map { m.decision($0.id) }
        m.click(other.photos[0].id)
        m.pickBest(number: 9)  // the group has 2 photos: nothing happens
        #expect(other.photos.map { m.decision($0.id) } == before && !m.canUndo)
        m.click(g.photos[0].id)
        m.pickBest(number: 3)
        let ids = g.photos.map(\.id)
        #expect(ids.map { m.decision($0) } == [.delete, .delete, .keep] && ids.map(m.isBest) == [false, false, true])
        #expect(m.pending.isEmpty)  // not confirmed: Return does that
        m.undoManager.undo()
        #expect(ids.map { m.decision($0) } == [.keep, .delete, .delete] && ids.map(m.isBest) == [true, false, false])
        m.undoManager.redo()
        #expect(ids.map(m.isBest) == [false, false, true])
        await m.select(.pending)
        await m.select(.pass("bursts"))  // the pick survives switching views
        #expect(ids.map(m.isBest) == [false, false, true] && ids.map { m.decision($0) } == [.delete, .delete, .keep])
    }

    @Test func passesWithoutGroupsShowMonthsNewestFirstInTheirOwnOrder() async throws {
        let photos = dated(["p1": 0, "p2": 40 * 86_400, "p3": 3_600])
        let (c, _) = try await makeCleanup(photos, vision: ["p1": vr(-0.9), "p2": vr(-0.8), "p3": vr(-0.95)])
        let m = ReviewModel(cleanup: c, dir: tempDir(), defaults: freshDefaults())
        await m.select(.pass("low-quality"))
        #expect(m.groups.map { $0.photos.map(\.id) } == [["p2"], ["p3", "p1"]])  // worst first within a month
        #expect(m.photos.map(\.id) == ["p2", "p3", "p1"])
        let g = m.groups[0]
        #expect(m.confirmHelp(g) == "Accept this month (Return)" && !m.canPickBest)
        #expect(m.confirmHelp(m.groups[1]) == "Accept this month")
    }

    @Test func theSelectedGroupShowsItsKeyNumbers() async throws {
        let (m, _, _) = try await twoBursts()
        let (a, b) = (m.groups[0], m.groups[1])
        #expect(m.isCurrent(a) && a.photos.map { m.keyNumber($0.id) } == Array(1...a.photos.count))
        #expect(b.photos.allSatisfy { m.keyNumber($0.id) == nil })
        m.click(b.photos[1].id)
        #expect(m.isCurrent(b) && m.keyNumber(b.photos[1].id) == 2 && m.keyNumber(a.photos[0].id) == nil)
        #expect(m.confirmHelp(a) == "Accept this group" && m.confirmHelp(b) == "Accept this group (Return)")
        #expect(m.pickBestHelp(b.photos[1].id).hasSuffix("(2)") && m.canPickBest)
    }

    @Test func confirmOnASectionNeedsNoSelection() async throws {
        let (m, _, _) = try await twoBursts()
        let gs = m.groups
        m.clearSelection()
        await m.confirm(gs[0])
        #expect(Set(m.pending.keys) == Set(gs[0].photos.map(\.id)) && m.groups.map(\.best) == [gs[1].best])
    }

    @Test func aPassShowsOneSectionAtATime() async throws {
        let (m, _, _) = try await twoBursts()
        let (a, b) = (m.groups[0], m.groups[1])
        #expect(m.currentGroup?.best == a.best && m.focusPosition == "Burst 1 of 2")
        m.click(a.photos[0].id)
        m.moveSelection(by: 5)  // the arrows stay in the section on screen
        #expect(m.anchor == a.photos.last?.id)
        m.mark([a.photos[1].id], .unsure)
        await m.confirm()  // the Unsure photo goes to Unsure with the rest of its section filed
        #expect(m.groups.map(\.best) == [b.best] && m.focusPosition == "Burst 1 of 1")
        #expect(m.unsure == [a.photos[1].id: "bursts"])
        await m.confirm()
        #expect(m.showsEmptyState && m.emptyStateLabel == ReviewModel.emptyState)
    }

    @Test func kMarksTheSelectionKeepWithoutAccepting() async throws {
        let (m, _, _) = try await twoBursts()
        let a = m.groups[0]
        m.click(a.photos[1].id)
        #expect(m.keepKeyLabel == Decision.keep.label && m.canKeepKey)
        await m.keepKey()
        #expect(m.decision(a.photos[1].id) == .keep && m.pending.isEmpty && m.groups.count == 2)
    }

    @Test func skipShowsTheNextSectionThenTheNextPass() async throws {
        let (m, _, _) = try await twoBursts()
        let (a, b) = (m.groups[0], m.groups[1])
        #expect(m.canSkip && m.currentGroup?.best == a.best)
        await m.skip()
        #expect(m.view == .pass("bursts") && m.currentGroup?.best == b.best && m.pending.isEmpty && m.groups.count == 2)
        #expect(m.canSkip == (m.nextToReview != nil))
        let next = m.nextToReview
        await m.skip()
        #expect(next == nil || m.view == next)
    }

    @Test func applyShowsOnlyOnApplyToPhotos() async throws {
        let (m, _, _) = try await twoBursts()
        await m.confirm()
        #expect(!m.pending.isEmpty && !m.showsApply)
        await m.select(.pending)
        #expect(m.showsApply)
    }

    @Test func doubleClickInABurstPicksThatShotAsBest() async throws {
        let (m, _, _) = try await twoBursts()
        let a = m.groups[0]
        let other = a.photos[1].id
        m.doubleTapped(other)
        #expect(m.isBest(other) && m.decision(other) == .keep)
        #expect(a.photos.filter { $0.id != other }.allSatisfy { m.decision($0.id) == .delete })
        #expect(m.pending.isEmpty)
    }

    @Test func pickBestThenConfirmFilesOnlyThatPhotoAsKeep() async throws {
        let (m, _, _) = try await twoBursts()
        let gs = m.groups
        let pick = gs[1].photos[1].id
        m.pickBest(pick)
        await m.confirm(gs[1])
        #expect(Set(m.pending.keys) == Set(gs[1].photos.map(\.id)))
        #expect(gs[1].photos.allSatisfy { m.pending[$0.id]?.keep == ($0.id == pick) })
        #expect(m.groups.map(\.best) == [gs[0].best])
    }

    @Test func undoStateFollowsTheLastActionAndClearsAfterUndo() async throws {
        let (m, _, _) = try await twoBursts()
        m.undoManager.groupsByEvent = false  // no run loop here to close the groups
        #expect(!m.canUndo && m.undoHelp == "Nothing to undo")
        await m.confirm()
        #expect(m.canUndo && m.undoName == ReviewModel.confirmLabel && m.undoHelp == "Undo Accept (⌘Z)")
        m.undoManager.undo()
        #expect(!m.canUndo && m.undoHelp == "Nothing to undo")
        m.undoManager.redo()
        #expect(m.canUndo)
    }
}

@MainActor
@Suite struct KeepLanguageTests {
    let en = Locale(identifier: "en_US")
    let utc = TimeZone(identifier: "UTC")!

    /// Two bursts a day apart, newest first: q (★), p and y (★), x, z.
    private func twoBursts() async throws -> ReviewModel {
        let photos = dated(["x": 0, "y": 1, "z": 2, "p": 86_400, "q": 86_401])
        let (c, _) = try await makeCleanup(
            photos, vision: ["x": vr(0.1), "y": vr(0.9), "z": vr(0.2), "p": vr(0.1), "q": vr(0.8)])
        let m = ReviewModel(cleanup: c, dir: tempDir(), defaults: freshDefaults())
        await m.select(.pass("bursts"))
        return m
    }

    @Test func headersCountWhatIsKeptAndRemoved() async throws {
        let m = try await twoBursts()
        #expect(m.summary == "5 photos · keeping 2 · removing 3")
        #expect(
            m.groups.map { m.header($0, locale: en, timeZone: utc) } == [
                "Burst on Jan 2, 2024 · keeping 1 · removing 1 similar photo",
                "Burst on Jan 1, 2024 · keeping 1 · removing 2 similar photos",
            ])
        m.mark(["x"], .unsure)
        m.mark(["p"], .keep)
        #expect(
            m.groups.map { m.header($0, locale: en, timeZone: utc) } == [
                "Burst on Jan 2, 2024 · keeping 2",
                "Burst on Jan 1, 2024 · keeping 1 · removing 1 similar photo · 1 unsure",
            ])
        #expect(m.othersLabel == "Other shots from this burst")
        await m.select(.unsure)
        #expect(m.othersLabel == nil)
    }

    @Test func whyThisPhotoNamesOnlyWhatWasMeasured() async throws {
        let m = try await twoBursts()
        // Nothing selected: the current group's ★. No faces in these bursts, so no face line.
        #expect(
            m.why
                == ReviewModel.Why(
                    id: "q", lines: [ok("Highest Vision aesthetics score in the group: 0.80 (next best 0.10)")]))
        m.click("y")
        #expect(m.why?.lines == [ok("Highest Vision aesthetics score in the group: 0.90 (next best 0.20)")])
        #expect(m.inspectorInfo()?.score == m.scoreLine("y") && m.scoreLine("y")?.contains("★ of 3") == true)
        m.click("x")  // a Remove mark gets its reasons too
        #expect(m.why?.lines == [no("Vision aesthetics score 0.10 (best in the group 0.90)")])
        #expect(m.inspectorInfo()?.score == m.scoreLine("x") && m.scoreLine("x") != nil)
        m.pickBest("x")
        #expect(
            m.why?.lines == [
                ok("You picked it as the best shot."), no("Vision aesthetics score 0.10 (best in the group 0.90)"),
            ])
        m.selectAll()
        #expect(m.why == nil)
    }

    @Test func whyThisPhotoNamesFacesAndEdits() async throws {
        let (c, _) = try await makeCleanup(
            dated(["a": 0, "b": 1]), vision: ["a": vr(0.2, face: 0.8), "b": vr(0.6, face: 0.3)])
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("bursts"))
        #expect(
            m.why
                == ReviewModel.Why(
                    id: "a",
                    lines: [
                        ok("Best face quality in the group: 0.80 (next best 0.30)"),
                        no("Vision aesthetics score 0.20 (best in the group 0.60)"),
                    ]))
        m.click("b")
        #expect(
            m.why?.lines == [
                no("Face quality 0.30 (best in the group 0.80)"),
                ok("Highest Vision aesthetics score in the group: 0.60 (next best 0.20)"),
            ])

        var burst = dated(["e": 0, "f": 1])
        burst[0].edited = true
        let (c2, _) = try await makeCleanup(burst, vision: ["e": vr(0.1), "f": vr(0.9)])
        let m2 = ReviewModel(cleanup: c2, dir: tempDir())
        await m2.select(.pass("bursts"))
        #expect(
            m2.why?.lines == [
                ok("You edited it in Photos."), no("Vision aesthetics score 0.10 (best in the group 0.90)"),
            ])
        await m2.select(.pass("similar"))
        #expect(m2.othersLabel == "Other shots from this moment")
    }

    @Test func whyThisPhotoCountsATieAsBest() async throws {
        let (c, _) = try await makeCleanup(dated(["a": 0, "b": 1]), vision: ["a": vr(0.5), "b": vr(0.5)])
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("bursts"))
        for id in ["a", "b"] {
            m.click(id)
            #expect(m.why?.lines == [ok("Highest Vision aesthetics score in the group: 0.50 (next best 0.50)")])
        }
    }

    @Test func whyThisPhotoGivesTheLowQualityScoreOnce() async throws {
        let (c, _) = try await makeCleanup([Photo(uuid: "a")], vision: ["a": vr(-0.8)])
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("low-quality"))
        #expect(m.why == nil)  // nothing selected outside Bursts and Similar
        m.click("a")
        #expect(m.why?.lines == [no("Score -0.80 · Low Quality at -0.75 or below")])
        #expect(m.inspectorInfo()?.score == nil)  // the Why section says it

        var edited = Photo(uuid: "e")
        edited.edited = true
        let (c2, _) = try await makeCleanup([edited], vision: ["e": vr(-0.9)])
        let m2 = ReviewModel(cleanup: c2, dir: tempDir())
        await m2.select(.pass("low-quality"))
        m2.click("e")
        #expect(m2.decision("e") == .keep)
        #expect(m2.why?.lines == [ok("You edited it in Photos."), no("Score -0.90 · Low Quality at -0.75 or below")])
    }

    @Test func whyThisPhotoGivesAVideosLength() async throws {
        let (c, _) = try await makeCleanup([
            Photo(uuid: "s", isMovie: true, duration: 1.5), Photo(uuid: "l", isMovie: true, duration: 45),
        ])
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("videos"))
        m.click("s")
        #expect(m.why?.lines == [no("1.5 seconds long: clips under 2 seconds are usually accidental.")])
        m.click("l")
        #expect(m.why?.lines == [ok("0:45 long: 2 seconds or longer is kept.")])
    }

    @Test func whyThisPhotoGivesTheVerdictReasonAndNothingWithoutOne() async throws {
        let (c, _) = try await makeCleanup(
            shots("k", "n"), verdicts: ["k": keepV], judge: FakeJudge(off: "off"))
        let m = ReviewModel(cleanup: c, dir: tempDir())
        await m.select(.pass("screenshots"))
        #expect(m.why == nil)  // nothing selected outside Bursts and Similar
        m.click("k")
        #expect(m.why?.lines == [ok("Apple Intelligence suggests keeping it: r")] && m.inspectorInfo()?.verdict == nil)
        m.click("n")
        #expect(m.why == nil && m.inspectorInfo() != nil)
    }
}

private func ok(_ text: String) -> ReviewModel.Why.Line { .init(text, keep: true) }
private func no(_ text: String) -> ReviewModel.Why.Line { .init(text, keep: false) }

/// Deletes like `base`, but every album add fails.
private struct AddFails: PhotoLibrary {
    let base: FakeLibrary
    func authorize() async -> String { await base.authorize() }
    func photos() throws -> [Photo] { try base.photos() }
    func vision(_ uuids: [String]) -> [String: VisionResult?] { base.vision(uuids) }
    func add(album: String, uuids: [String]) throws -> Int { throw LibraryError.failed("album refused") }
    func delete(uuids: [String]) throws -> Int { try base.delete(uuids: uuids) }
    func waitingMembers() throws -> Set<String> { try base.waitingMembers() }
    func exportable() throws -> [ExportItem] { try base.exportable() }
    func exportName(_ uuid: String) -> String? { base.exportName(uuid) }
    func export(_ uuid: String, stem: String, to dest: URL) async throws {
        try await base.export(uuid, stem: stem, to: dest)
    }
    func importIndex() throws -> [LibraryShot] { try base.importIndex() }
    func fileNames(_ uuid: String) -> Set<String> { base.fileNames(uuid) }
    func pictureKey(_ uuid: String) -> [UInt8]? { base.pictureKey(uuid) }
}
