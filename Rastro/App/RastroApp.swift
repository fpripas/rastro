import SwiftUI

@main
struct RastroApp: App {
    var body: some Scene {
        WindowGroup("Rastro") {
            BrowserWindow()
                .frame(minWidth: 720, minHeight: 420)
        }
        .defaultSize(width: 1200, height: 760)
        // One slim toolbar row: navigation buttons and the folder name share it.
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .commands { RastroCommands() }
    }
}

private struct BrowserWindow: View {
    @State private var model: BrowserModel?

    var body: some View {
        Group {
            if let model {
                ContentView(model: model)
                    .focusedSceneValue(\.browserModel, model)
            } else {
                ProgressView()
            }
        }
        .task {
            guard model == nil else { return }
            let startPath = ProcessInfo.processInfo.environment[StartupOptions.startPathVariable]
            let scope = await StartupOptions.initialScope(startPath: startPath)
            guard !Task.isCancelled else { return }
            model = BrowserModel(pins: startPath == nil ? .shared : .unsaved, initialScope: scope, remembersFolder: startPath == nil)
        }
    }
}
