import AppKit
import SwiftUI

extension FocusedValues {
    @Entry var browserModel: BrowserModel?
}

struct RastroCommands: Commands {
    @FocusedValue(\.browserModel) private var model

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Divider()
            Button("Reveal in Finder") { model?.revealInFinder() }
                .keyboardShortcut("r", modifiers: [.command, .option])
                .disabled(model?.canRevealInFinder != true)
            OpenWithMenu(model: model)
            Button(model?.isTargetPinned == true ? "Unpin Folder" : "Pin Folder") { model?.togglePin() }
                .disabled(model?.canTogglePin != true)
        }

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Absolute Path") { model?.copyAbsolutePath() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(model?.canCopyPath != true)
            Button("Copy Git-Relative Path") { model?.copyGitRelativePath() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(model?.canCopyGitRelativePath != true)
        }

        CommandGroup(after: .toolbar) {
            Button(model?.isStatusBarVisible == true ? "Hide Status Bar" : "Show Status Bar") { model?.isStatusBarVisible.toggle() }
                .keyboardShortcut("/", modifiers: .command)
                .disabled(model == nil)
            Divider()
            Button("Zoom In") { model?.zoom(.zoomIn) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(model?.canZoom(.zoomIn) != true)
            Button("Zoom Out") { model?.zoom(.zoomOut) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(model?.canZoom(.zoomOut) != true)
            Button("Actual Size") { model?.zoom(.actualSize) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(model?.canZoom(.actualSize) != true)
        }

        CommandGroup(after: .sidebar) {
            Toggle("Show Hidden Files", isOn: Binding(
                get: { model?.showHiddenFiles == true },
                set: { model?.showHiddenFiles = $0 }
            ))
            .keyboardShortcut(".", modifiers: [.command, .shift])
            .disabled(model == nil)
            Button("Collapse All Folders") { model?.tree.collapseAllFolders() }
                .disabled(model == nil)
            Divider()
            Button("Focus Navigation") { model?.focus(.navigation) }
                .keyboardShortcut("1", modifiers: .command)
                .disabled(model == nil)
            Button("Focus Preview") { model?.focus(.preview) }
                .keyboardShortcut("2", modifiers: .command)
                .disabled(model == nil)
            Button("Focus Inspector") { model?.focus(.inspector) }
                .keyboardShortcut("3", modifiers: .command)
                .disabled(model == nil)
            Divider()
            Button("Show Local Changes") { model?.showLocalChanges() }
                .disabled(model?.canShowLocalChanges != true)
            Button("Back to Working Copy") { model?.showWorkingCopy() }
                .disabled(model?.isShowingRevision != true)
            Divider()
        }

        // ⌘←, ⌘→ and ⌘↑ are handled by the file list itself, so they keep their text meaning elsewhere.
        CommandMenu("Go") {
            Button("Back") { model?.goBack() }
                .disabled(model?.canGoBack != true || model?.isGoToFolderPresented == true)
            Button("Forward") { model?.goForward() }
                .disabled(model?.canGoForward != true || model?.isGoToFolderPresented == true)
            Button("Enclosing Folder") { model?.goToParent() }
                .disabled(model?.canGoToParent != true || model?.isGoToFolderPresented == true)
            Divider()
            Button("Home") { model?.goHome() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(model?.isGoToFolderPresented != false)
            Button("Locations") { model?.goToLocations() }
                .disabled(model?.isGoToFolderPresented != false)
            Button("Pinned") { model?.goToPinned() }
                .disabled(model?.isGoToFolderPresented != false)
            Divider()
            Button("Go to Folder…") { model?.isGoToFolderPresented = true }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(model?.isGoToFolderPresented != false)
        }
    }
}

/// The current item's Open With choices: its default app first, then the others.
struct OpenWithMenu: View {
    let model: BrowserModel?
    /// Shows an icon in place of the title; the title stays for VoiceOver.
    var showsIcon = false

    var body: some View {
        let applications = model?.openWithApplications ?? .none
        Menu {
            if let app = applications.defaultApp {
                Button {
                    model?.open(with: app)
                } label: {
                    Label { Text("\(FileActions.name(of: app)) (default)") } icon: { Image(nsImage: FileActions.icon(of: app)) }
                }
                if !applications.others.isEmpty { Divider() }
            }
            ForEach(applications.others, id: \.self) { app in
                Button {
                    model?.open(with: app)
                } label: {
                    Label { Text(FileActions.name(of: app)) } icon: { Image(nsImage: FileActions.icon(of: app)) }
                }
            }
        } label: {
            if showsIcon {
                Label("Open With", systemImage: "arrow.up.forward.app")
                    .labelStyle(.iconOnly)
            } else {
                Text("Open With")
            }
        }
        .disabled(applications.isEmpty)
    }
}
