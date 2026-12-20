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
