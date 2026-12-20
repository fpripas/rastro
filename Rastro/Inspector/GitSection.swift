import SwiftUI

/// Git context in the inspector. Nothing at all outside a repository; one quiet line when Git
/// can't describe the item; otherwise the repository and the item's path inside it.
struct GitSection: View {
    let model: BrowserModel
    static let remoteLimit = 3

    var body: some View {
        switch model.git {
        case .none:
            EmptyView()
        case .unavailable(let message):
            Section("Git") {
                Text(message)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        case .repository(let summary):
            let repository = summary.location.repository
            Section("Git") {
                LabeledContent("Repository") {
                    Text(repository.name).textSelection(.enabled).multilineTextAlignment(.trailing)
                }
                .help(PathFormatting.absolutePath(of: repository.rootURL))
                if repository.isLinkedWorktree {
                    LabeledContent("Worktree") {
                        if let main = repository.mainWorktreeURL {
                            Text("Linked to \(main.lastPathComponent)").help(PathFormatting.absolutePath(of: main))
                        } else {
                            Text("Linked")
                        }
                    }
                }
                if let superproject = repository.superprojectURL {
                    LabeledContent("Submodule of") {
                        Text(superproject.lastPathComponent).help(PathFormatting.absolutePath(of: superproject))
                    }
                }
                if let branch = summary.branch {
                    BranchRows(branch: branch)
                }
                if let status = summary.status {
                    LabeledContent("Status", value: status.title)
                } else if let note = summary.statusNote {
                    Text(note)
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                ForEach(summary.remotes.prefix(Self.remoteLimit)) { remote in
                    LabeledContent("Remote") {
                        VStack(alignment: .trailing, spacing: 2) {
                            Text(remote.name)
                            Text(remote.displayURL)
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                                .truncationMode(.middle)
                                .textSelection(.enabled)
                        }
                    }
                }
                if summary.remotes.count > Self.remoteLimit {
                    LabeledContent("Remotes", value: String(localized: "\(summary.remotes.count - Self.remoteLimit) more"))
                }
                if summary.isPartialClone {
                    LabeledContent("Clone") {
                        Text("Partial").help("Objects that aren’t on this Mac are never downloaded.")
                    }
                }
            }
            Section("Path in Repository") {
                Text(summary.location.relativePath)
                    .font(.callout)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("Path in repository")
                    .accessibilityValue(summary.location.relativePath)
                Button("Copy Git-Relative Path") { model.copyGitRelativePath() }
                    .disabled(!model.canCopyGitRelativePath)
                    .help("Copy the path relative to the repository root (⌥⌘C)")
            }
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

/// Branch, detached HEAD or unborn branch, and the upstream with ahead/behind counts.
private struct BranchRows: View {
    let branch: GitBranch

    var body: some View {
        LabeledContent("Branch") {
            switch branch.head {
            case .branch(let name):
                if branch.commit == nil {
                    Text("\(name) (no commits yet)")
                } else {
                    Text(name).textSelection(.enabled)
                }
            case .detached:
                Text("Detached at \(branch.shortCommit ?? "?")")
                    .help(branch.commit ?? "")
            }
        }
        if let upstream = branch.upstream {
            LabeledContent("Upstream") {
                VStack(alignment: .trailing, spacing: 2) {
                    Text(upstream)
                    if let ahead = branch.ahead, let behind = branch.behind {
                        Text(Self.comparison(ahead: ahead, behind: behind))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .help("Compared with the last fetch. Rastro never fetches.")
        }
    }

    static func comparison(ahead: Int, behind: Int) -> String {
        switch (ahead, behind) {
        case (0, 0): String(localized: "Up to date")
        case (_, 0): String(localized: "\(ahead) ahead")
        case (0, _): String(localized: "\(behind) behind")
        default: String(localized: "\(ahead) ahead, \(behind) behind")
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
                        Text("\(commit.shortHash) · \(commit.author) · \(commit.date.formatted(date: .abbreviated, time: .omitted))")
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
                    Text("Renames aren’t followed in a partial clone.").font(.caption).foregroundStyle(.secondary)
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
