import AppKit
import Photos
import PhotosCleanupCore
import SwiftUI

/// The review screen: sidebar, toolbar and grid. Every label and decision comes from `ReviewModel`.
struct ReviewScreen: View {
    let model: ReviewModel
    let thumbnails: Thumbnails
    @State private var position = ScrollPosition(edge: .top)
    @State private var size = CGSize(width: 800, height: 600)
    @FocusState private var focused: Bool
    @AppStorage(sectionsKey) private var sections = Period.auto

    /// The adaptive grid fits as many columns as the width allows.
    private var columns: Int { max(1, Int((size.width - 2 * gridPadding + 4) / (model.cellSize + 4))) }
    private let gridPadding: CGFloat = 12

    private var pollKey: String { "\(model.view.passKey ?? "")\(model.progress.pending > 0)" }
    private var countsKey: [Int] {
        [model.loading ? 1 : 0, model.committing ? 1 : 0, model.progress.pending == 0 ? 1 : 0, model.pending.count]
    }

    private var items: [PassPhoto] {
        model.view == .deleted ? model.deleted.map { PassPhoto(photo: $0) } : model.photos
    }

    private var selection: Binding<ReviewView?> {
        Binding(get: { model.view }, set: { v in if let v, v != model.view { Task { await model.select(v) } } })
    }

    var body: some View {
        @Bindable var model = model
        return NavigationSplitView {
            List(selection: selection) {
                ForEach(model.sidebar) { section in
                    Section(section.title) {
                        ForEach(section.items) { item in
                            HStack {
                                Label(item.title, systemImage: item.icon)
                                if let p = item.progress {
                                    Spacer()
                                    ProgressView(value: p).progressViewStyle(.circular).controlSize(.mini)
                                        .tint(.accentColor)  // a selected row draws it grey, near-invisible early on
                                }
                            }
                            // The tooltip goes on the row's own content, full width: after .badge it never showed.
                            .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            .help(item.help)
                            // A Text badge: .badge(Int) hides 0, and a pass's 0 says it found nothing.
                            .badge(item.progress == nil ? item.badge.map { Text($0.formatted()) } : nil)
                            .tag(item.view)
                            .accessibilityIdentifier(item.view.sidebarID)
                        }
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 160, ideal: 200)
        } detail: {
            content
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .navigationTitle(model.windowTitle)
                .navigationSubtitle(model.windowSubtitle)
                // Inside .inspector: outside it, the insets draw over the header instead of pushing it down.
                .safeAreaInset(edge: .top, spacing: 0) { if !model.runSteps.isEmpty { runStrip } }
                .safeAreaInset(edge: .bottom, spacing: 0) { statusBar }
                .toolbar { toolbar }
                .inspector(isPresented: $model.showsInspector) {
                    InspectorView(model: model, thumbnails: thumbnails) { focused = true }
                        .inspectorColumnWidth(min: 220, ideal: 260, max: 400)
                }
                .confirmationDialog(model.cancelAllTitle, isPresented: $model.confirmingCancelAll) {
                    Button("Cancel Accepted", role: .destructive) { model.cancelAll() }
                        .accessibilityIdentifier("cancel-all-confirm")
                } message: {
                    Text(ReviewModel.cancelAllNote)
                }
                .confirmationDialog("Apply to Photos?", isPresented: $model.confirmingApply) {
                    Button("Apply") { Task { await model.apply() } }
                        .accessibilityIdentifier("apply-confirm")
                    if model.applyOffersExport {
                        Button("Export…") { Task { await model.select(.export) } }
                    }
                } message: {
                    Text(
                        model.applyPreview
                            .joined(separator: "\n"))
                }
        }
        .focusedSceneValue(\.reviewModel, model)
        .onChange(of: model.anchor) {
            guard let a = model.anchor else { return }
            if let j = model.sectionJump, j.photo == a {
                position.scrollTo(id: sectionID(j.key), anchor: .top)
            } else {
                position.scrollTo(id: a)
            }
        }
        .onChange(of: model.currentGroup?.best) { if model.inPass { position.scrollTo(edge: .top) } }
        .onChange(of: model.view) { model.showsInspector = savedInspector(model.view) }
        .onChange(of: model.showsInspector) {
            UserDefaults.standard.set(model.showsInspector, forKey: inspectorKey(model.view))
        }
        .onChange(of: model.zoom) {
            UserDefaults.standard.set(model.zoom, forKey: zoomKey)
            thumbnails.setCell(model.cellSize)
        }
        .onChange(of: model.aspectFit) { UserDefaults.standard.set(model.aspectFit, forKey: aspectFitKey) }
        .onChange(of: sections, initial: true) { model.period = sections }
        .task(id: pollKey) {
            while model.inPass && model.progress.pending > 0 {
                try? await Task.sleep(for: .seconds(2))
                if Task.isCancelled { return }
                await model.refresh()
            }
        }
        .task(id: model.export.running) {
            while model.export.running && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await model.pollExport()
            }
        }
        .task(id: model.importBusy) {
            while model.importBusy != nil && !Task.isCancelled {
                await model.pollImport()
                try? await Task.sleep(for: .seconds(1))
            }
        }
        .task { await model.refreshExport() }  // the Export badge; the photo list read takes a moment
        .task(id: countsKey) {
            guard !model.loading && !model.committing else { return }
            await model.refreshCounts()
            // Badges appear as Vision finishes; rings move while it or the verdicts run, in any view.
            while (model.countsPending || model.jobsRunning) && !Task.isCancelled {
                try? await Task.sleep(for: .seconds(2))
                await model.refreshPassCounts()
            }
        }
    }

    @ToolbarContentBuilder private var toolbar: some ToolbarContent {
        if showsGrid {
            ToolbarItemGroup {
                Button("Zoom Out", systemImage: "minus") { model.zoomOut() }.disabled(!model.canZoomOut)
                    .accessibilityIdentifier("zoom-out")
                Button("Zoom In", systemImage: "plus") { model.zoomIn() }.disabled(!model.canZoomIn)
                    .accessibilityIdentifier("zoom-in")
            }
            ToolbarItem {
                @Bindable var model = model
                Toggle(model.aspectToggleLabel, systemImage: "aspectratio", isOn: $model.aspectFit)
                    .help(model.aspectToggleLabel)
                    .accessibilityIdentifier("aspect-toggle")
            }
        }
        ToolbarItem {
            Button("Undo", systemImage: "arrow.uturn.backward") { model.undoManager.undo() }
                .disabled(!model.canUndo)
                .help(model.undoHelp)
                .accessibilityIdentifier("undo")
        }
        ToolbarItem {
            Button(model.inspectorToggleLabel, systemImage: "info.circle") { model.showsInspector.toggle() }
                .accessibilityIdentifier("inspector-toggle")
        }
        if model.view == .deleted {
            ToolbarItem {
                Button(model.deleteInPhotosLabel, systemImage: "trash") { Task { await model.deleteInPhotos() } }
                    .labelStyle(.titleAndIcon)
                    .disabled(!model.canDeleteInPhotos)
                    .accessibilityIdentifier("delete-in-photos")
            }
        }
        if model.view == .pending {
            ToolbarItem {
                Button(ReviewModel.cancelAllLabel, systemImage: "arrow.uturn.backward") { model.askCancelAll() }
                    .labelStyle(.titleAndIcon)
                    .disabled(!model.canCancelAll)
                    .accessibilityIdentifier("cancel-all")
            }
        }
        if model.showsApply {
            ToolbarItem { applyButton }
        }
    }

    private var applyButton: some View {
        Button(model.applyButtonLabel) { Task { await model.askApply() } }
            .buttonStyle(.borderedProminent)
            .disabled(!model.canApply)
            .accessibilityIdentifier("apply")
    }

    /// One line under the grid for what used to be banners: after a move, To be deleted's albums, errors.
    @ViewBuilder private var statusBar: some View {
        let lines = [
            model.banner, model.error, model.progressError, model.verdictsOff.map { "\($0). Everything else works." },
        ]
        .compactMap { $0 }
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 2) {
                ForEach(lines, id: \.self) { Text($0) }
            }
            .font(.callout).foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(.bar)
        }
    }

    /// The window shows a photo grid: not Export, Import or an empty state.
    private var showsGrid: Bool {
        ![.export, .importFolders, .overview].contains(model.view) && !model.showsEmptyState
    }

    @ViewBuilder private var content: some View {
        if model.view == .overview {
            OverviewView(model: model)
        } else if model.view == .export {
            ExportView(model: model)
        } else if model.view == .importFolders {
            ImportView(model: model)
        } else if model.showsEmptyState {
            ContentUnavailableView {
                Label(model.emptyStateLabel, systemImage: model.emptyStateIcon)
            } actions: {
                if model.canMark, let label = model.continueLabel {
                    Button(label) { Task { await model.advance() } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("continue")
                }
            }
        } else {
            VStack(spacing: 0) {
                if model.showsHeader { header }
                grid
            }
        }
    }

    /// During a cleanup run: which pass of how many, and one bar for the whole run.
    private var runStrip: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(model.runLabel).font(.caption).foregroundStyle(.secondary)
            ProgressView(value: model.runProgress)
        }
        .padding(.horizontal, gridPadding).padding(.vertical, 6)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("cleanup-progress")
    }

    /// Above the grid, outside its ScrollView so it stays put: the pass's caption; in a
    /// pass also where the section on screen is, and its Skip and Accept.
    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let caption = model.passCaption {
                Text(caption).help(model.captionHelp ?? "")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let g = model.currentGroup, let at = model.focusPosition {
                HStack(spacing: 12) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(at).font(.subheadline.weight(.semibold)).accessibilityIdentifier("focus-position")
                        Text(ReviewModel.focusNote).font(.callout).foregroundStyle(.secondary)
                    }
                    if let p = model.sectionChoice {
                        Picker(
                            "Sections",
                            selection: Binding(
                                get: { p },
                                set: {
                                    model.sectionChoice = $0
                                    focused = true
                                })
                        ) {
                            ForEach(Period.allCases, id: \.self) { Text(model.sectionLabel($0)).tag($0) }
                        }
                        .pickerStyle(.menu).labelsHidden().fixedSize()
                        .help(ReviewModel.sectionHelp)
                        .accessibilityIdentifier("section-size")
                    }
                    Button(ReviewModel.skipLabel) {
                        focused = true
                        Task { await model.skip() }
                    }
                    .help(model.skipHelp)
                    .disabled(!model.canSkip)
                    .accessibilityIdentifier("skip")
                    Button(ReviewModel.confirmLabel) {
                        focused = true
                        Task { await model.confirm(g) }
                    }
                    .buttonStyle(.borderedProminent)
                    .help(model.confirmHelp(g))
                    .disabled(!model.canConfirm)
                    .accessibilityIdentifier("confirm-\(g.best)")
                }
            }
        }
        .focusable(false)  // keys stay with the grid
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, gridPadding).padding(.vertical, 8)
        .background(.bar)
        .overlay(alignment: .bottom) { Divider() }
    }

    private var grid: some View {
        // One ScrollView for every list: a second one would leave keyboard focus on the old one.
        ScrollView {
            if model.inPass {
                if let g = model.currentGroup { focusSection(g) }
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(
                            .adaptive(minimum: model.cellSize, maximum: model.cellSize * cellGrowth), spacing: 4)
                    ], spacing: 4
                ) {
                    if model.view == .pending {
                        ForEach(model.pendingGroups, id: \.best) { group in
                            Section {
                                ForEach(group.photos) { cell(PassPhoto(photo: $0)) }
                            } header: {
                                Text(model.header(group)).font(.headline)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                            }
                        }
                    } else if model.hasSections {
                        let verdicts = Dictionary(model.photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
                        ForEach(model.groups, id: \.best) { group in
                            Section {
                                ForEach(group.photos) { photo in
                                    cell(verdicts[photo.id] ?? PassPhoto(photo: photo))
                                }
                            } header: {
                                HStack {
                                    Text(model.header(group)).font(.headline)
                                    confirmButton(group)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading).padding(.top, 8)
                                .id(sectionID(group.best))
                            }
                        }
                    } else {
                        ForEach(items) { cell($0) }
                    }
                }
                .padding(.horizontal, gridPadding)
            }
        }
        .scrollPosition($position)
        .keyboardSelection(model: model, focused: $focused, size: $size) { move($0) }
        .overlay {  // an overlay, not a swap: the grid stays in the hierarchy and keeps keyboard focus
            if let p = model.preview {
                PhotoPreview(preview: p, thumbnails: thumbnails).onTapGesture { model.closePreview() }
            }
        }
    }

    /// An arrow key: the model moves the selection; `onChange(of: model.anchor)` scrolls it into view.
    private func move(_ key: KeyEquivalent) {
        let step = model.previewing ? 1 : columns  // in the preview, up and down are one photo like left and right
        if model.isGrouped && !model.previewing && (key == .upArrow || key == .downArrow) {
            return model.moveSection(by: key == .upArrow ? -1 : 1)  // one row per group
        }
        switch key {
        case .leftArrow: model.moveSelection(by: -1)
        case .rightArrow: model.moveSelection(by: 1)
        case .upArrow: model.moveSelection(by: -step)
        default: model.moveSelection(by: step)
        }
    }

    /// A pass's one section on screen. Bursts and Similar: the ★ as the hero, 1.8× the cell (capped so the
    /// row fits), the other shots smaller beside it, wrapping. The other passes: the month's photos.
    private func focusSection(_ group: BurstGroup) -> some View {
        let star = model.isGrouped ? group.photos.first { model.isBest($0.id) } ?? group.photos[0] : nil
        let rest = group.photos.filter { $0.id != star?.id }.map { PassPhoto(photo: $0) }
        let verdicts = Dictionary(model.photos.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let width = size.width - 2 * gridPadding
        let small = (model.cellSize * 0.6).rounded()
        let big = max(model.cellSize, min((model.cellSize * 1.8).rounded(), 420, width - small - 8))
        let perRow = max(1, Int((width - big) / (small + 4)))
        let rows = stride(from: 0, to: rest.count, by: perRow).map { Array(rest[$0..<min($0 + perRow, rest.count)]) }
        return VStack(alignment: .leading, spacing: 8) {
            Text(model.header(group)).font(.headline).padding(.top, 8)
            if let star {
                HStack(alignment: .top, spacing: 4) {
                    cell(PassPhoto(photo: star), large: big).frame(width: big, height: big).id(star.id)
                    VStack(alignment: .leading, spacing: 4) {
                        if !rest.isEmpty, let others = model.othersLabel {
                            Text(others).font(.caption).foregroundStyle(.secondary).frame(height: 16)
                        }
                        ForEach(rows.indices, id: \.self) { r in
                            HStack(spacing: 4) {
                                ForEach(rows[r]) {
                                    cell(verdicts[$0.id] ?? $0, compact: true).frame(width: small, height: small)
                                }
                            }
                        }
                    }
                }
            } else {
                LazyVGrid(
                    columns: [
                        GridItem(.adaptive(minimum: model.cellSize, maximum: model.cellSize * cellGrowth), spacing: 4)
                    ],
                    spacing: 4
                ) {
                    ForEach(rest) { p in cell(verdicts[p.id] ?? p) }
                }
            }
        }
        .padding(.horizontal, gridPadding)
    }

    /// Files the section's Keep and Remove marks: Unsure's sections each have one.
    private func confirmButton(_ group: BurstGroup) -> some View {
        Button(ReviewModel.confirmLabel) {
            focused = true
            Task { await model.confirm(group) }
        }
        .help(model.confirmHelp(group))
        .controlSize(.small).focusable(false)
        .disabled(!model.canConfirm)
        .accessibilityIdentifier("confirm-\(group.best)")
    }

    private func cell(_ p: PassPhoto, compact: Bool = false, large: CGFloat? = nil) -> some View {
        let mark: PhotoCell.Mark =
            switch model.view {
            case .deleted: .deleteMe
            case .pending: model.pending[p.id]?.keep == true ? .none : .decision(.delete)
            case .pass, .unsure: model.decision(p.id).map { .decision($0) } ?? .none
            case .export, .importFolders, .overview: .none
            }
        return PhotoCell(
            photo: p, mark: mark, selected: model.selected.contains(p.id), best: model.isBest(p.id), compact: compact,
            large: large,
            pickBest: model.canPickBest
                ? {
                    focused = true
                    model.pickBest(p.id)
                } : nil,
            pickBestHelp: model.pickBestHelp(p.id),
            label: model.accessibilityLabel(p), thumbnails: thumbnails, aspectFit: model.aspectFit || large != nil,
            onTap: {
                focused = true  // keys go to the grid, not the ScrollView's own arrow scrolling
                let mods = NSEvent.modifierFlags
                if NSApp.currentEvent?.clickCount == 2, mods.isDisjoint(with: [.shift, .command]) {
                    return model.doubleTapped(p.id)
                }
                model.click(p.id, extend: mods.contains(.shift), toggle: mods.contains(.command))
            }
        )
        .help(model.view == .deleted ? model.deletedAlbum[p.id] ?? "" : "")
    }
}

extension View {
    /// The grid takes keyboard focus: arrows move the selection, Space toggles the preview, ⌘A selects all,
    /// Return accepts the current section, and 1–9 in Bursts and Similar pick its ★. K and ⌫ are menu commands.
    fileprivate func keyboardSelection(
        model: ReviewModel, focused: FocusState<Bool>.Binding, size: Binding<CGSize>,
        move: @escaping (KeyEquivalent) -> Void
    ) -> some View {
        self
            .onGeometryChange(for: CGSize.self) {
                $0.size
            } action: {
                size.wrappedValue = $0
            }
            .focusable()
            .focused(focused)
            .focusEffectDisabled()
            .onAppear { focused.wrappedValue = true }
            .onKeyPress(keys: [.leftArrow, .rightArrow, .upArrow, .downArrow]) { press in
                move(press.key)
                return .handled
            }
            .onKeyPress(.space) {
                model.togglePreview()
                return .handled
            }
            .onKeyPress(.return) {
                guard model.canConfirm && !model.previewing else { return .ignored }
                Task { await model.confirm() }
                return .handled
            }
            .onKeyPress(characters: CharacterSet(charactersIn: "123456789")) { press in
                guard model.canPickBest && !model.previewing, let n = Int(press.characters) else {
                    return .ignored
                }
                model.pickBest(number: n)
                return .handled
            }
            .onKeyPress(.escape) {
                guard model.previewing else { return .ignored }
                model.closePreview()
                return .handled
            }
            .background {
                Button("Select All") { model.selectAll() }.keyboardShortcut("a").hidden()
            }
    }
}

extension ReviewView {
    var sidebarID: String {
        switch self {
        case .overview: "tab-overview"
        case .pass(let key): "tab-\(key)"
        case .unsure: "tab-unsure"
        case .deleted: "tab-deleted"
        case .export: "tab-export"
        case .importFolders: "tab-import"
        case .pending: "tab-pending"
        }
    }
}

extension FocusedValues {
    @Entry var reviewModel: ReviewModel?
}

/// Edit > Undo and Redo drive the model's UndoManager directly, not the window's.
/// Photo > Keep (K) and Remove (⌫) are menu items because the default Edit > Delete takes ⌫ before
/// the grid sees it. Disabled outside the review window, so they don't steal keys from Settings.
struct ReviewCommands: Commands {
    @FocusedValue(\.reviewModel) private var model

    var body: some Commands {
        CommandMenu("Photo") {
            Button(model?.keepKeyLabel ?? Decision.keep.label) { Task { await model?.keepKey() } }
                .keyboardShortcut("k", modifiers: [])
                .accessibilityIdentifier("mark-keep")
                .disabled(model?.canKeepKey != true)
            // ⌫ also sends back from Apply to Photos and removes an Import folder: this menu item owns the key everywhere.
            Button(model?.deleteKeyLabel ?? Decision.delete.label) { model?.deleteKey() }
                .keyboardShortcut(.delete, modifiers: [])
                .accessibilityIdentifier("mark-delete")
                .disabled(model?.canDeleteKey != true)
            Button(Decision.unsure.label) { model?.markSelection(.unsure) }
                .keyboardShortcut("?", modifiers: [])
                .accessibilityIdentifier("mark-unsure")
                .disabled(model?.canMarkUnsure != true)
            // No shortcut: a bare Return key equivalent would also catch Return in dialogs; the grid handles it.
            Button(ReviewModel.confirmLabel) { Task { await model?.confirm() } }.disabled(
                model?.canConfirm != true)
            Divider()
            // No shortcut here: the grid's own Space handler toggles the preview, and a bare-Space key equivalent would also catch Space in dialogs.
            Button(model?.inspectorToggleLabel ?? "Show Info") { model?.showsInspector.toggle() }
                .keyboardShortcut("i").disabled(model == nil)
            Button("Preview (Space)") { model?.togglePreview() }.disabled(model == nil)
            Button(model?.deleteInPhotosLabel ?? "Delete in Photos…") { Task { await model?.deleteInPhotos() } }
                .disabled(model?.canDeleteInPhotos != true)
            Button(model?.applyButtonLabel ?? "Apply to Photos…") { Task { await model?.askApply() } }
                .disabled(model?.canApply != true)
            if canShowInPhotos {
                Button(ReviewModel.showInPhotosLabel) { Task { await model?.showInPhotos(run: runAppleScript) } }
                    .keyboardShortcut("r").disabled(model?.canShowInPhotos != true)
            }
        }
        CommandGroup(after: .toolbar) {
            Divider()
            Button("Zoom In") { model?.zoomIn() }
                .keyboardShortcut("+").disabled(model?.canZoomIn != true)
            Button("Zoom Out") { model?.zoomOut() }
                .keyboardShortcut("-").disabled(model?.canZoomOut != true)
            Button(model?.aspectToggleLabel ?? "Show Whole Photos") { model?.aspectFit.toggle() }
                .disabled(model == nil)
            Divider()
            Button("Next Section") { model?.moveSection(by: 1) }
                .keyboardShortcut(.downArrow, modifiers: .option)
                .disabled(model?.canMoveSection != true)
            Button("Previous Section") { model?.moveSection(by: -1) }
                .keyboardShortcut(.upArrow, modifiers: .option)
                .disabled(model?.canMoveSection != true)
            Divider()
            ForEach(ReviewModel.menuTabs, id: \.title) { tab in
                Button(tab.title) { if let model { Task { await model.select(tab.view) } } }
                    .optionalShortcut(ReviewModel.menuKey(tab.view))
                    .disabled(model == nil)
            }
        }
        CommandGroup(replacing: .importExport) {
            Button("Export…") { if let model { Task { await model.select(.export) } } }
                .disabled(model == nil)
            Button("Import…") { if let model { Task { await model.select(.importFolders) } } }
                .disabled(model == nil)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") { if let u = model?.undoManager, u.canUndo { u.undo() } }
                .keyboardShortcut("z")
            Button("Redo") { if let u = model?.undoManager, u.canRedo { u.redo() } }
                .keyboardShortcut("z", modifiers: [.command, .shift])
        }
    }
}

/// The Info panel is open or closed per view; a view never set starts open if it shows photos.
func inspectorKey(_ v: ReviewView) -> String { "showsInspector.\(v.sidebarID)" }
func savedInspector(_ v: ReviewView) -> Bool {
    UserDefaults.standard.object(forKey: inspectorKey(v)) as? Bool
        ?? ![.export, .importFolders, .overview].contains(v)
}
let zoomKey = "gridZoom"
let aspectFitKey = "gridAspectFit"

private struct ScriptError: LocalizedError {
    let errorDescription: String?
}

/// Runs AppleScript off the main thread. The first run asks for Automation access to Photos.
private func runAppleScript(_ source: String) async throws {
    try await Task.detached {
        var info: NSDictionary?
        _ = NSAppleScript(source: source)?.executeAndReturnError(&info)
        if let info { throw ScriptError(errorDescription: info[NSAppleScript.errorMessage] as? String ?? "\(info)") }
    }.value
}

/// A section header's scroll id. Prefixed: a burst's key is its best photo's id, which its cell already uses.
private func sectionID(_ key: String) -> String { "section-\(key)" }

/// The Info panel. Nothing in it takes focus: marking hands focus back to the grid so the arrows keep working.
struct InspectorView: View {
    let model: ReviewModel
    let thumbnails: Thumbnails
    let refocus: () -> Void

    var body: some View {
        if let info = model.inspectorInfo() {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    image(info.id)
                    if let why = model.why { whySection(why) }
                    Text(info.date).font(.headline)
                    Text(info.kind).foregroundStyle(.secondary)
                    if let v = info.verdict { Text(v) }
                    if let s = info.score { Text(s) }
                    Text(info.albums).foregroundStyle(.secondary)
                    if let t = info.target { Text(t) }
                    if let d = info.decision {
                        Picker(
                            "Mark",
                            selection: Binding(
                                get: { d },
                                set: {
                                    model.mark([info.id], $0)
                                    refocus()
                                })
                        ) {
                            Text(Decision.keep.label).tag(Decision.keep)
                            Text(Decision.delete.label).tag(Decision.delete)
                            if model.canMarkUnsure { Text(Decision.unsure.label).tag(Decision.unsure) }
                        }
                        .pickerStyle(.segmented).labelsHidden().focusable(false)
                    }
                    if canShowInPhotos {
                        Button(ReviewModel.showInPhotosLabel) {
                            Task {
                                await model.showInPhotos(run: runAppleScript)
                                refocus()
                            }
                        }
                        .focusable(false)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else if let why = model.why {
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    image(why.id)
                    whySection(why)
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        } else {
            Text(model.inspectorPlaceholder).foregroundStyle(.secondary)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func image(_ id: String) -> some View {
        Color.gray.opacity(0.15).frame(height: 200)
            .overlay { LargeImage(id: id, side: 260, thumbnails: thumbnails) }
            .clipShape(.rect(cornerRadius: 4))
    }

    private func whySection(_ why: ReviewModel.Why) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(ReviewModel.whyTitle).font(.headline)
            ForEach(Array(why.lines.enumerated()), id: \.offset) { _, line in
                Label {
                    Text(line.text)
                } icon: {
                    Image(systemName: line.keep ? "checkmark.circle.fill" : "xmark.circle.fill")
                        .foregroundStyle(line.keep ? .green : .red)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(line.keep ? "Keep" : "Remove"): \(line.text)")
            }
        }
        .accessibilityIdentifier("why-this-photo")
    }
}

extension View {
    @ViewBuilder fileprivate func optionalShortcut(_ key: Character?) -> some View {
        if let key { keyboardShortcut(KeyEquivalent(key)) } else { self }
    }
}
