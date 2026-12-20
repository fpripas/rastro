import AppKit
import SwiftUI

/// File details on the left and Git context on the right, under the preview and inspector like
/// Finder's status bar. Clicking the branch shows the repository details in a popover.
struct StatusBar: View {
    let model: BrowserModel

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 12) {
                if let metadata = model.metadata {
                    FileDetails(metadata: metadata)
                }
                Spacer(minLength: 12)
                GitStatusItem(git: model.git)
                    .layoutPriority(1)
            }
            .font(.system(size: NSFont.smallSystemFontSize))
            .foregroundStyle(.secondary)
            .lineLimit(1)
            .padding(.horizontal, 10)
            .frame(height: 24)
        }
        .background(.bar)
    }
}

/// Kind, size, created and modified, as one line that truncates at the end.
private struct FileDetails: View {
    let metadata: FileMetadata

    var body: some View {
        Text(parts.joined(separator: "  ·  "))
            .truncationMode(.tail)
            .help(help)
            .accessibilityLabel(parts.joined(separator: ", "))
    }

    private var parts: [String] {
        var parts = [metadata.kind]
        if let size = metadata.size {
            parts.append(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
        }
        if let created = metadata.created {
            parts.append(String(localized: "Created \(created.formatted(date: .abbreviated, time: .shortened))"))
        }
        if let modified = metadata.modified {
            parts.append(String(localized: "Modified \(modified.formatted(date: .abbreviated, time: .shortened))"))
        }
        return parts
    }

    private var help: String {
        guard let size = metadata.size, size >= 1000 else { return parts.joined(separator: "\n") }
        return (parts + [String(localized: "\(size.formatted()) bytes")]).joined(separator: "\n")
    }
}

/// The branch with ahead/behind counts and the item's status. Nothing outside a repository.
private struct GitStatusItem: View {
    let git: GitState
    @State private var isShowingDetails = false

    var body: some View {
        switch git {
        case .none:
            EmptyView()
        case .unavailable(let message):
            Button { isShowingDetails.toggle() } label: {
                Label("Git unavailable", systemImage: "exclamationmark.triangle")
            }
            .buttonStyle(.borderless)
            .help(message)
            .popover(isPresented: $isShowingDetails, arrowEdge: .top) {
                Text(message)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(width: 280, alignment: .leading)
                    .padding(14)
            }
        case .repository(let summary):
            HStack(spacing: 8) {
                Button { isShowingDetails.toggle() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.triangle.branch")
                        Text(summary.branch?.title ?? summary.location.repository.name)
                        if let counts = summary.branch?.shortComparison {
                            Text(counts).monospacedDigit()
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .help("Show repository details")
                .accessibilityLabel(accessibilityLabel(for: summary))
                .popover(isPresented: $isShowingDetails, arrowEdge: .top) {
                    GitDetailsView(summary: summary)
                }
                if let status = summary.status {
                    Text(status.title)
                        .accessibilityLabel("Git status: \(status.title)")
                }
            }
        }
    }

    private func accessibilityLabel(for summary: GitSummary) -> String {
        var parts = [String(localized: "Repository \(summary.location.repository.name)")]
        if let branch = summary.branch {
            parts.append(branch.title)
            if let ahead = branch.ahead, let behind = branch.behind, ahead + behind > 0 {
                parts.append(GitBranch.comparison(ahead: ahead, behind: behind))
            }
        }
        return parts.joined(separator: ", ")
    }
}

/// Everything Rastro knows about the repository, read locally. Nothing here is fetched.
struct GitDetailsView: View {
    let summary: GitSummary
    static let remoteLimit = 8

    var body: some View {
        let repository = summary.location.repository
        Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 8) {
            row("Repository") {
                Text(repository.name).fontWeight(.medium)
                Text(PathFormatting.absolutePath(of: repository.rootURL))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if repository.isLinkedWorktree {
                row("Worktree") {
                    if let main = repository.mainWorktreeURL {
                        Text("Linked to \(main.lastPathComponent)").help(PathFormatting.absolutePath(of: main))
                    } else {
                        Text("Linked")
                    }
                }
            }
            if let superproject = repository.superprojectURL {
                row("Submodule of") {
                    Text(superproject.lastPathComponent).help(PathFormatting.absolutePath(of: superproject))
                }
            }
            if let branch = summary.branch {
                row("Branch") {
                    Text(branch.title).textSelection(.enabled).help(branch.commit ?? "")
                }
                if let upstream = branch.upstream {
                    row("Upstream") {
                        Text(upstream)
                        if let ahead = branch.ahead, let behind = branch.behind {
                            Text(GitBranch.comparison(ahead: ahead, behind: behind))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                    }
                    .help("Compared with the last fetch. Rastro never fetches.")
                }
            }
            if let status = summary.status {
                row("Status") { Text(status.title) }
            } else if let note = summary.statusNote {
                row("Status") {
                    Text(note).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            }
            ForEach(summary.remotes.prefix(Self.remoteLimit)) { remote in
                row("Remote") {
                    Text(remote.name)
                    Text(remote.displayURL)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                        .truncationMode(.middle)
                        .textSelection(.enabled)
                }
            }
            if summary.remotes.count > Self.remoteLimit {
                row("Remotes") { Text("\(summary.remotes.count - Self.remoteLimit) more") }
            }
            if summary.isPartialClone {
                row("Clone") {
                    Text("Partial")
                    Text("Objects that aren’t on this Mac are never downloaded.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .frame(width: 320, alignment: .leading)
        .padding(14)
    }

    private func row(_ title: LocalizedStringKey, @ViewBuilder content: () -> some View) -> some View {
        GridRow {
            Text(title)
                .foregroundStyle(.secondary)
                .gridColumnAlignment(.trailing)
            VStack(alignment: .leading, spacing: 2) { content() }
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .accessibilityElement(children: .combine)
    }
}

extension GitBranch {
    /// The branch name, "Detached at …", or the unborn branch's name.
    var title: String {
        switch head {
        case .branch(let name):
            commit == nil ? String(localized: "\(name) (no commits yet)") : name
        case .detached:
            String(localized: "Detached at \(shortCommit ?? "?")")
        }
    }

    /// "↑2 ↓1" for the status bar; nil when up to date or without an upstream.
    var shortComparison: String? {
        guard let ahead, let behind, ahead + behind > 0 else { return nil }
        return [ahead > 0 ? "↑\(ahead)" : nil, behind > 0 ? "↓\(behind)" : nil].compactMap { $0 }.joined(separator: " ")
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
