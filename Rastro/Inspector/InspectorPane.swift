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
                        } accessories: {
                            if metadata.exists { fileActions }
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
    /// Reveal in Finder and Open With, as icons after the absolute path's copy button.
    @ViewBuilder var fileActions: some View {
        Button { model.revealInFinder() } label: {
            Label("Reveal in Finder", systemImage: "folder")
                .labelStyle(.iconOnly)
                .frame(width: 16, height: 14)
        }
        .buttonStyle(.borderless)
        .controlSize(.small)
        .foregroundStyle(.secondary)
        .help("Reveal in Finder (⌥⌘R)")
        OpenWithMenu(model: model, showsIcon: true)
            .menuStyle(.borderlessButton)
            .controlSize(.small)
            .foregroundStyle(.secondary)
            .fixedSize()
            .help("Open With")
    }
}

/// A caption, the selectable path under it, and a small copy button that briefly shows a
/// checkmark, followed by any other actions for the path.
private struct PathRow<Accessories: View>: View {
    let title: LocalizedStringKey
    let path: String
    var copyLabel: LocalizedStringKey?
    var copyHelp: LocalizedStringKey = ""
    var isCopyEnabled = true
    var copy: (() -> Void)?
    @ViewBuilder var accessories: Accessories

    @State private var didCopy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(alignment: .center, spacing: 8) {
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
                accessories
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

extension PathRow where Accessories == EmptyView {
    init(title: LocalizedStringKey, path: String, copyLabel: LocalizedStringKey? = nil, copyHelp: LocalizedStringKey = "",
         isCopyEnabled: Bool = true, copy: (() -> Void)? = nil) {
        self.init(title: title, path: path, copyLabel: copyLabel, copyHelp: copyHelp, isCopyEnabled: isCopyEnabled,
                  copy: copy, accessories: { EmptyView() })
    }
}
