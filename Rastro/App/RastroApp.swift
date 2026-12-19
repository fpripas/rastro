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
        .commands { RastroCommands(model: model) }
    }
}
