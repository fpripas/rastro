import AppKit
import SwiftUI

/// Ordinary metadata for the selection, or the current folder when nothing is selected.
struct InspectorPane: View {
    let model: BrowserModel
    var focusedPane: FocusState<Pane?>.Binding

    var body: some View {
        Group {
            if let metadata = model.metadata {
                Form {
                    Section {
                        LabeledContent("Name") {
                            Text(metadata.name).textSelection(.enabled).multilineTextAlignment(.trailing)
                        }
                        LabeledContent("Kind", value: metadata.kind)
                        if let size = metadata.size {
                            LabeledContent("Size") {
                                VStack(alignment: .trailing, spacing: 2) {
                                    Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                    if size >= 1000 {
                                        Text("\(size.formatted()) bytes").font(.caption).foregroundStyle(.secondary)
                                    }
                                }
                            }
                        }
                        if let created = metadata.created {
                            LabeledContent("Created", value: created.formatted(date: .numeric, time: .shortened))
                        }
                        if let modified = metadata.modified {
                            LabeledContent("Modified", value: modified.formatted(date: .numeric, time: .shortened))
                        }
                        if let destination = metadata.linkDestination {
                            LabeledContent("Link to") {
                                Text(destination).textSelection(.enabled).multilineTextAlignment(.trailing)
                            }
                        }
                    }
                    Section("Path") {
                        Text(metadata.absolutePath)
                            .font(.callout)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("Absolute path")
                            .accessibilityValue(metadata.absolutePath)
                        Button("Copy Absolute Path") { model.copyAbsolutePath() }
                            .help("Copy the absolute path to the clipboard (⇧⌘C)")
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
