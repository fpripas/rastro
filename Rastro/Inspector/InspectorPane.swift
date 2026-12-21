import AppKit
import SwiftUI

/// The selection's paths and, in a repository, its history. Kind, size and dates are in the
/// status bar; the name is in the preview header.
struct InspectorPane: View {
    let model: BrowserModel
    var focusedPane: FocusState<Pane?>.Binding

    var body: some View {
        Group {
            if let metadata = model.metadata {
                Form {
                    Section("Path") {
                        PathRow(title: "Absolute", path: metadata.absolutePath,
                                copyLabel: "Copy Absolute Path", copyHelp: "Copy the absolute path (⇧⌘C)") {
                            model.copyAbsolutePath()
                        }
                        if case .repository(let summary) = model.git {
                            PathRow(title: "In Repository", path: summary.location.relativePath,
                                    copyLabel: "Copy Git-Relative Path", copyHelp: "Copy the path relative to the repository root (⌥⌘C)",
                                    isCopyEnabled: model.canCopyGitRelativePath) {
                                model.copyGitRelativePath()
                            }
                        }
                        if let destination = metadata.linkDestination {
                            PathRow(title: "Link To", path: destination)
                        }
                        if metadata.exists {
                            fileActions
                        }
                    }
                    GitSection(model: model)
                }
                .formStyle(.grouped)
            } else if model.target == nil {
                ContentUnavailableView("No Selection", systemImage: "info.circle")
            } else {
                Color.clear
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused(focusedPane, equals: .inspector)
    }
}

extension InspectorPane {
    /// Icons, so both fit on one line however narrow the inspector is.
    var fileActions: some View {
        HStack(spacing: 10) {
            Button { model.revealInFinder() } label: {
                Label("Reveal in Finder", systemImage: "folder")
                    .labelStyle(.iconOnly)
            }
            .help("Reveal in Finder (⌥⌘R)")
            OpenWithMenu(model: model, showsIcon: true)
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Open With")
            Spacer(minLength: 0)
        }
        .buttonStyle(.borderless)
        .controlSize(.large)
        .padding(.vertical, 2)
    }
}

/// A caption, the selectable path under it, and a small copy button that briefly shows a checkmark.
private struct PathRow: View {
    let title: LocalizedStringKey
    let path: String
    var copyLabel: LocalizedStringKey?
    var copyHelp: LocalizedStringKey = ""
    var isCopyEnabled = true
    var copy: (() -> Void)?

    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center) {
                Text(title)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                Spacer(minLength: 4)
                if let copy, let copyLabel {
                    Button {
                        copy()
                        didCopy = true
                    } label: {
                        Label(copyLabel, systemImage: didCopy ? "checkmark" : "doc.on.doc")
                            .labelStyle(.iconOnly)
                            .contentTransition(.symbolEffect(.replace))
                            .frame(width: 16, height: 14)
                    }
                    .buttonStyle(.borderless)
                    .controlSize(.small)
                    .foregroundStyle(didCopy ? Color.accentColor : .secondary)
                    .disabled(!isCopyEnabled)
                    .help(copyHelp)
                    .task(id: didCopy) {
                        guard didCopy else { return }
                        try? await Task.sleep(for: .seconds(1.5))
                        didCopy = false
                    }
                }
            }
            Text(path)
                .font(.callout)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(title)
                .accessibilityValue(path)
        }
        .onChange(of: path) { didCopy = false }
    }
}
