import SwiftUI

/// Git context in the inspector. Nothing at all outside a repository; one quiet line when Git
/// can't describe the item; otherwise the repository and the item's path inside it.
struct GitSection: View {
    let model: BrowserModel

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
