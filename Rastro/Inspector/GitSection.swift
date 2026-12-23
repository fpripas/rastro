import SwiftUI

/// The selected file's or folder's history in the inspector. Branch, status and repository details live in
/// the status bar; outside a repository this shows nothing.
struct GitSection: View {
    let model: BrowserModel

    var body: some View {
        if let history = model.commitHistory, history.isFolder {
            FolderHistorySection(model: model, history: history)
        } else if case .repository(let summary) = model.git {
            if summary.hasHistory, let history = model.commitHistory {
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
    let history: CommitHistory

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
                        CommitSummary(commit: commit)
                    }
                    .accessibilityLabel(CommitSummary.accessibilityLabel(for: commit))
                }
                if page.hasMore { MoreCommitsButton(model: model, history: history) }
                if !page.followsRenames {
                    Text(summary.isPartialClone ? "Renames aren’t followed in a partial clone." : "Rename history is unavailable while Git status is unavailable.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            } else if history.isLoading {
                LoadingRow(title: "Loading history…")
            }
            if let error = history.error { NoteRow(text: error) }
        }
    }
}

/// A folder's commits, newest first. Choosing one shows the files it changed below it; choosing a
/// file opens its changes in the middle panel and finds it in the file list.
private struct FolderHistorySection: View {
    let model: BrowserModel
    let history: CommitHistory

    var body: some View {
        // The path above can be a commit's file, so the title says whose commits these are.
        Section("Commits in \(history.target.pathKey == "/" ? "/" : history.target.lastPathComponent)") {
            if let page = history.page {
                ForEach(page.commits) { commit in
                    let isOpen = history.openCommits.contains(commit.hash)
                    VStack(alignment: .leading, spacing: 2) {
                        HistoryRow(isSelected: false, help: commit.hash) {
                            model.toggleCommit(commit)
                        } content: {
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Image(systemName: "chevron.right")
                                    .font(.caption2.weight(.semibold))
                                    .foregroundStyle(.secondary)
                                    .rotationEffect(.degrees(isOpen ? 90 : 0))
                                VStack(alignment: .leading, spacing: 2) { CommitSummary(commit: commit) }
                            }
                        }
                        .accessibilityLabel(CommitSummary.accessibilityLabel(for: commit))
                        .accessibilityValue(isOpen ? "Expanded" : "Collapsed")
                        if isOpen { files(of: commit).padding(.leading, 16) }
                    }
                }
                if page.commits.isEmpty {
                    NoteRow(text: String(localized: "No commits have changed this folder."))
                }
                if page.hasMore { MoreCommitsButton(model: model, history: history) }
            } else if history.isLoading {
                LoadingRow(title: "Loading commits…")
            }
            if let error = history.error { NoteRow(text: error) }
        }
    }

    @ViewBuilder private func files(of commit: GitCommit) -> some View {
        switch history.files[commit.hash] {
        case .loaded(let list)?:
            ForEach(list.files) { file in
                let path = relativePath(of: file)
                HistoryRow(isSelected: model.isShowing(file, in: commit), help: help(for: file)) {
                    model.showCommitFile(file, in: commit)
                } content: {
                    CommitFileLabel(path: path, change: file.change)
                }
                .accessibilityLabel("\(file.change?.title ?? String(localized: "Changed")), \(path)")
            }
            if list.files.isEmpty {
                NoteRow(text: String(localized: "This commit changed no files."))
            }
            if list.hasMore {
                NoteRow(text: String(localized: "Only the first \(list.files.count.formatted()) files are listed."))
            }
        case .failed(let message)?:
            NoteRow(text: message)
        case .loading?, nil:
            LoadingRow(title: "Loading files…")
        }
    }

    private func help(for file: GitCommitFile) -> String {
        guard let previous = file.previousPath else { return file.path }
        return String(localized: "\(file.path)\nRenamed from \(previous)")
    }

    /// The file's path below the folder, which every row shares.
    private func relativePath(of file: GitCommitFile) -> String {
        let folder = history.request.location.relativePath
        guard folder != ".", file.path.hasPrefix(folder + "/") else { return file.path }
        return String(file.path.dropFirst(folder.count + 1))
    }
}

/// A letter for the change, the file's name and, below it, its folder.
private struct CommitFileLabel: View {
    let path: String
    let change: GitChange?

    var body: some View {
        let folder = (path as NSString).deletingLastPathComponent
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(change?.letter ?? "•")
                .font(.caption.monospaced().weight(.semibold))
                .foregroundStyle(color)
                .frame(width: 10)
            VStack(alignment: .leading, spacing: 1) {
                Text((path as NSString).lastPathComponent)
                    .font(.callout)
                    .lineLimit(1)
                    .truncationMode(.middle)
                if !folder.isEmpty {
                    Text(folder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.head)
                }
            }
        }
    }

    private var color: Color {
        switch change {
        case .added?, .copied?: .green
        case .deleted?: .red
        case .renamed?: .blue
        default: .secondary
        }
    }
}

private struct CommitSummary: View {
    let commit: GitCommit

    var body: some View {
        Text(commit.displaySubject).lineLimit(2)
        Text("\(commit.date.formatted(date: .abbreviated, time: .omitted)) · \(commit.author)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .lineLimit(1)
    }

    static func accessibilityLabel(for commit: GitCommit) -> Text {
        Text("\(commit.displaySubject), commit \(commit.shortHash) by \(commit.author), \(commit.date.formatted(date: .long, time: .shortened))")
    }
}

private struct MoreCommitsButton: View {
    let model: BrowserModel
    let history: CommitHistory

    var body: some View {
        Button(history.isLoading ? "Loading…" : "Show More") { model.loadMoreHistory() }
            .disabled(history.isLoading)
    }
}

private struct LoadingRow: View {
    let title: LocalizedStringKey

    var body: some View {
        HStack(spacing: 6) {
            ProgressView().controlSize(.small)
            Text(title).foregroundStyle(.secondary)
        }
    }
}

private struct NoteRow: View {
    let text: String

    var body: some View {
        Text(text).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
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
