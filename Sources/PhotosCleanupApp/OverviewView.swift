import PhotosCleanupCore
import SwiftUI

/// The Overview: totals to date, what’s left in each pass and Unsure, and Start Cleanup. Labels come from `ReviewModel`.
struct OverviewView: View {
    let model: ReviewModel

    var body: some View {
        Form {
            if !model.overviewTotals.isEmpty {
                Section {
                    HStack(spacing: 0) {
                        ForEach(Array(model.overviewTotals.enumerated()), id: \.element.id) { i, total in
                            if i > 0 { Divider().padding(.horizontal, 16) }
                            TotalTile(total: total)
                        }
                    }
                    .padding(.vertical, 6)
                } footer: {
                    if let note = model.overviewTotalsNote() {
                        Text(note).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            Section {
                Text(model.overviewHeadline).font(.title2.weight(.semibold))
                    .accessibilityIdentifier("overview-headline")
                ForEach(model.overviewNotes, id: \.self) { Text($0).foregroundStyle(.secondary) }
                Label(ReviewModel.safetyNote, systemImage: "checkmark.shield")
                    .accessibilityIdentifier("overview-safety")
                if model.nextToReview != nil {
                    Button(ReviewModel.startLabel) { Task { await model.advance() } }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .accessibilityIdentifier("start-cleanup")
                }
            }
            Section {
                ForEach(model.overviewRows) { row in
                    Button {
                        Task { await model.select(row.view) }
                    } label: {
                        LabeledContent {
                            if let n = row.count { Text(n.formatted()) } else { ProgressView().controlSize(.small) }
                        } label: {
                            Text(row.title)
                            if let c = row.caption { Text(c) }
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("overview-\(row.view.sidebarID)")
                }
            }
        }
        .formStyle(.grouped)
    }
}

/// One total: the count large, its name under it.
private struct TotalTile: View {
    let total: ReviewModel.OverviewTotal

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Group {
                if let n = total.count {
                    Text(n.formatted()).monospacedDigit()
                } else {
                    ProgressView().controlSize(.small)
                }
            }
            .font(.system(size: 28, weight: .semibold, design: .rounded))
            .frame(height: 34, alignment: .leading)
            Text(total.title).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("overview-total-\(total.id)")
    }
}
