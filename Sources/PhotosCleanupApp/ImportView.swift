import AppKit
import PhotosCleanupCore
import SwiftUI

/// The Import screen: checked folders on the left, the selected folder's counts and actions on the
/// right. Labels come from `ReviewModel`.
struct ImportView: View {
    let model: ReviewModel
    @State private var confirmingSort = false
    @State private var showingNext = false

    var body: some View {
        @Bindable var model = model
        // Not HSplitView: an AppKit split view inside the window's NavigationSplitView loops on layout and crashes.
        HStack(spacing: 0) {
            VStack(spacing: 0) {
                List(selection: $model.importFolder) {
                    ForEach(model.importFolders, id: \.self) { url in
                        HStack {
                            VStack(alignment: .leading) {
                                Text(url.lastPathComponent)
                                Text(model.importFolderCounts(url)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Remove from List", systemImage: "xmark.circle.fill") {
                                model.removeImportFolder(url)
                            }
                            .labelStyle(.iconOnly).buttonStyle(.borderless).foregroundStyle(.secondary)
                            .help("Remove from List. The folder itself stays on disk.")
                            .disabled(model.importBusy != nil)
                        }
                        .help(model.pathLabel(url))
                        .tag(url)
                        .contextMenu {
                            Button("Remove from List", systemImage: "minus") { model.removeImportFolder(url) }
                                .disabled(model.importBusy != nil)
                        }
                    }
                }
                HStack {
                    Button("Add Folder…", systemImage: "plus") {
                        if let url = pickFolder(prompt: "Add") { Task { await model.addImportFolder(url) } }
                    }
                    .accessibilityIdentifier("import-add-folder")
                    Button("Remove from List", systemImage: "minus") {
                        if let url = model.importFolder { model.removeImportFolder(url) }
                    }
                    .help("Remove from List (⌫). The folder itself stays on disk.")
                    .disabled(model.importFolder == nil || model.importBusy != nil)
                    .accessibilityIdentifier("import-remove-folder")
                    Spacer()
                }
                .labelStyle(.iconOnly).buttonStyle(.borderless).padding(6)
            }
            .frame(width: 240)
            Divider()
            detail.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        // Both bounds given: the column's min size stops tracking the content, which otherwise feeds
        // NavigationSplitView a new min width per update and trips AppKit's constraint-pass limit.
        .frame(minWidth: 0, maxWidth: .infinity, minHeight: 0, maxHeight: .infinity)
        .task(id: model.importFolder) {  // checks aren't saved: check a folder the first time it's shown
            if let url = model.importFolder, model.importScans[url] == nil { await model.checkImportFolder(url) }
        }
        .confirmationDialog("Import from this folder?", isPresented: $confirmingSort) {
            Button("Sort") {
                Task {
                    await model.sortImportFolder()
                    showingNext = model.importFailures.isEmpty
                }
            }
            .accessibilityIdentifier("import-sort-confirm")
        } message: {
            Text(model.importSortPreview + "\n\nFiles move within the folder. Nothing is deleted.")
        }
        .sheet(isPresented: $showingNext) { nextSteps }
    }

    /// After the sort: the 3 folders and what to do with each, since Photos does the import.
    private var nextSteps: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(ReviewModel.importNextTitle).font(.headline)
            Text(ReviewModel.importNextIntro)
            ForEach(ReviewModel.importNextFolders, id: \.folder) { f in
                VStack(alignment: .leading, spacing: 2) {
                    Label(f.folder, systemImage: "folder").bold()
                    Text(f.what).foregroundStyle(.secondary)
                }
            }
            Text(ReviewModel.importNextOutro)
            HStack {
                Button("Show in Finder") { if let url = model.importFolder { NSWorkspace.shared.open(url) } }
                Spacer()
                Button("Done") { showingNext = false }.keyboardShortcut(.cancelAction)
                if demoDirectory == nil, let inbox = model.importInbox {
                    Button("Open in Photos") {
                        openInPhotos(inbox)
                        showingNext = false
                    }
                    .keyboardShortcut(.defaultAction)
                }
            }
        }
        .fixedSize(horizontal: false, vertical: true)
        .padding(20)
        .frame(width: 440)
    }

    @ViewBuilder private var detail: some View {
        if let url = model.importFolder {
            Form {
                Section {
                    LabeledContent("Folder") { Text(model.pathLabel(url)).textSelection(.enabled) }
                }
                Section {
                    ForEach(model.importStatusCounts, id: \.status) { LabeledContent($0.status, value: "\($0.count)") }
                    if let p = model.importProgressLabel {
                        ProgressView(value: fraction) { Text(p).lineLimit(1).truncationMode(.middle) }
                    }
                } header: {
                    Text(model.importScan == nil ? "Not checked yet" : "Files")
                }
                Section {
                    HStack {
                        Button("Check Again") { Task { await model.checkImportFolder(url) } }
                            .disabled(!model.canCheckImport)
                            .accessibilityIdentifier("import-check")
                        Spacer()
                        // Already sorted: it only shows how to finish in Photos.
                        Button("Import…") {
                            if model.canSortImport { confirmingSort = true } else { showingNext = true }
                        }
                        .disabled(!model.canImport)
                        .help(model.canImport ? "" : "Nothing to import: everything in this folder is in Photos.")
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("import-start")
                    }
                    HStack {
                        Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) }
                            .accessibilityIdentifier("import-show-in-finder")
                        Spacer()
                    }
                } footer: {
                    Text(
                        "Import moves new files into Not in Photos, files you already have into Already in Photos, and files with no camera date into Check date. After importing in Photos, click Check Again."
                    )
                    .foregroundStyle(.secondary)
                }
                if !model.importFailures.isEmpty {
                    Section("Not moved") {
                        ForEach(model.importFailures, id: \.self) { Text($0).textSelection(.enabled) }
                    }
                }
            }
            .formStyle(.grouped)
        } else {
            ContentUnavailableView {
                Label("No folders", systemImage: "folder.badge.plus")
            } description: {
                Text("Add a folder of old photos to see which ones aren’t in your library yet.")
            } actions: {
                Button("Add Folder…") {
                    if let url = pickFolder(prompt: "Add") { Task { await model.addImportFolder(url) } }
                }
                .accessibilityIdentifier("import-add-folder-empty")
            }
        }
    }

    private var fraction: Double {
        model.importProgress.total == 0 ? 0 : Double(model.importProgress.done) / Double(model.importProgress.total)
    }
}

@MainActor func pickFolder(prompt: String) -> URL? {
    let panel = NSOpenPanel()
    panel.canChooseDirectories = true
    panel.canChooseFiles = false
    panel.canCreateDirectories = true
    panel.prompt = prompt
    return panel.runModal() == .OK ? panel.url : nil
}

/// Opening a folder with Photos shows its import window for that folder.
@MainActor func openInPhotos(_ url: URL) {
    guard let photos = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Photos") else { return }
    NSWorkspace.shared.open([url], withApplicationAt: photos, configuration: NSWorkspace.OpenConfiguration())
}
