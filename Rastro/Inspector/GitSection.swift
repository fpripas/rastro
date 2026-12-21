import SwiftUI

/// The selected file's history in the inspector. Branch, status and repository details live in
/// the status bar; outside a repository this shows nothing.
struct GitSection: View {
    let model: BrowserModel

    var body: some View {
        if case .repository(let summary) = model.git {
            if summary.hasHistory, let history = model.fileHistory {
                HistorySection(model: model, summary: summary, history: history)
            } else if !summary.location.isFolder, case .file(let state)? = summary.status, !state.isTracked {
                Section("History") {
                    Text(state == .ignored ? "Ignored files have no history." : "History starts once the file is committed.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                }
            }
        }
    }
}

/// The file's commits, newest first, plus its local changes. Choosing one shows it in the middle panel.
private struct HistorySection: View {
    let model: BrowserModel
    let summary: GitSummary
    let history: FileHistory

    var body: some View {
        Section("History") {
            if summary.hasLocalChanges {
                HistoryRow(isSelected: model.revision?.request.isLocalChanges == true, help: String(localized: "Show the changes since the last commit")) {
                    model.showLocalChanges()
                } content: {
                    Text("Local Changes").fontWeight(.medium)
                    Text("Not committed").font(.caption).foregroundStyle(.secondary)
                }
            }
            if let page = history.page {
                ForEach(page.commits) { commit in
                    HistoryRow(isSelected: model.revision?.request.commit?.hash == commit.hash, help: commit.hash) {
                        model.showRevision(commit)
                    } content: {
                        Text(commit.displaySubject).lineLimit(2)
                        Text("\(commit.date.formatted(date: .abbreviated, time: .omitted)) · \(commit.author)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    .accessibilityLabel("\(commit.displaySubject), commit \(commit.shortHash) by \(commit.author), \(commit.date.formatted(date: .long, time: .shortened))")
                }
                if page.hasMore {
                    Button(history.isLoading ? "Loading…" : "Show More") { model.loadMoreHistory() }
                        .disabled(history.isLoading)
                }
                if !page.followsRenames {
                    Text(summary.isPartialClone ? "Renames aren’t followed in a partial clone." : "Rename history is unavailable while Git status is unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if history.isLoading {
                HStack(spacing: 6) {
                    ProgressView().controlSize(.small)
                    Text("Loading history…").foregroundStyle(.secondary)
                }
            }
            if let error = history.error {
                Text(error).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

private struct HistoryRow<Content: View>: View {
    let isSelected: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder var content: Content

    var body: some View {
        Button(action: action) {
            VStack(alignment: .leading, spacing: 2) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .padding(.horizontal, 6)
        .background(isSelected ? Color.accentColor.opacity(0.18) : .clear, in: RoundedRectangle(cornerRadius: 5))
        .padding(.horizontal, -6)
        .help(help)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }
}
