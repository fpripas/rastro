import SwiftUI

struct RastroCommands: Commands {
    let model: BrowserModel

    var body: some Commands {
        // One window, no documents.
        CommandGroup(replacing: .newItem) {}

        CommandGroup(after: .pasteboard) {
            Divider()
            Button("Copy Absolute Path") { model.copyAbsolutePath() }
                .keyboardShortcut("c", modifiers: [.command, .shift])
                .disabled(!model.canCopyPath)
            Button("Copy Git-Relative Path") { model.copyGitRelativePath() }
                .keyboardShortcut("c", modifiers: [.command, .option])
                .disabled(!model.canCopyGitRelativePath)
        }

        CommandGroup(after: .toolbar) {
            Button(model.isStatusBarVisible ? "Hide Status Bar" : "Show Status Bar") { model.isStatusBarVisible.toggle() }
                .keyboardShortcut("/", modifiers: .command)
            Divider()
            Button("Zoom In") { model.zoom(.zoomIn) }
                .keyboardShortcut("+", modifiers: .command)
                .disabled(!model.canZoom(.zoomIn))
            Button("Zoom Out") { model.zoom(.zoomOut) }
                .keyboardShortcut("-", modifiers: .command)
                .disabled(!model.canZoom(.zoomOut))
            Button("Actual Size") { model.zoom(.actualSize) }
                .keyboardShortcut("0", modifiers: .command)
                .disabled(!model.canZoom(.actualSize))
        }

        CommandGroup(after: .sidebar) {
            Toggle("Show Hidden Files", isOn: Binding(
                get: { model.showHiddenFiles },
                set: { model.showHiddenFiles = $0 }
            ))
            .keyboardShortcut(".", modifiers: [.command, .shift])
            Divider()
            Button("Focus Navigation") { model.focus(.navigation) }
                .keyboardShortcut("1", modifiers: .command)
            Button("Focus Preview") { model.focus(.preview) }
                .keyboardShortcut("2", modifiers: .command)
            Button("Focus Inspector") { model.focus(.inspector) }
                .keyboardShortcut("3", modifiers: .command)
            Divider()
            Button("Show Local Changes") { model.showLocalChanges() }
                .disabled(!model.canShowLocalChanges)
            Button("Back to Working Copy") { model.showWorkingCopy() }
                .disabled(!model.isShowingRevision)
            Divider()
        }

        // ⌘←, ⌘→ and ⌘↑ are handled by the file list itself, so they keep their text meaning elsewhere.
        CommandMenu("Go") {
            Button("Back") { model.goBack() }
                .disabled(!model.canGoBack || model.isGoToFolderPresented)
            Button("Forward") { model.goForward() }
                .disabled(!model.canGoForward || model.isGoToFolderPresented)
            Button("Enclosing Folder") { model.goToParent() }
                .disabled(!model.canGoToParent || model.isGoToFolderPresented)
            Divider()
            Button("Home") { model.goHome() }
                .keyboardShortcut("h", modifiers: [.command, .shift])
                .disabled(model.isGoToFolderPresented)
            Button("Locations") { model.goToLocations() }
                .disabled(model.isGoToFolderPresented)
            Divider()
            Button("Go to Folder…") { model.isGoToFolderPresented = true }
                .keyboardShortcut("g", modifiers: [.command, .shift])
                .disabled(model.isGoToFolderPresented)
        }
    }
}
