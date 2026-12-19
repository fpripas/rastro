import SwiftUI

@main
struct RastroApp: App {
    @State private var model = BrowserModel(initialScope: StartupOptions.initialScope)

    var body: some Scene {
        Window("Rastro", id: "main") {
            ContentView(model: model)
                .frame(minWidth: 720, minHeight: 420)
        }
        .defaultSize(width: 1200, height: 760)
        // One slim toolbar row: navigation buttons and the folder name share it.
        .windowToolbarStyle(.unifiedCompact(showsTitle: true))
        .commands { RastroCommands(model: model) }
    }
}
