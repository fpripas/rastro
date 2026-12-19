import SwiftUI

/// One window, three areas: navigation (left), preview (middle, most of the width), inspector (right).
struct ContentView: View {
    @Bindable var model: BrowserModel
    @FocusState private var focusedPane: Pane?

    var body: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            FileTreeView(controller: model.tree)
                .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 480)
        } detail: {
            PreviewPane(model: model, focusedPane: $focusedPane)
                .inspector(isPresented: $model.isInspectorPresented) {
                    InspectorPane(model: model, focusedPane: $focusedPane)
                        .inspectorColumnWidth(min: 220, ideal: 280, max: 480)
                }
        }
        .navigationTitle(model.title)
        .navigationSubtitle(model.subtitle)
        .toolbar {
            ToolbarItemGroup(placement: .navigation) {
                Button { model.goBack() } label: { Label("Back", systemImage: "chevron.backward") }
                    .disabled(!model.canGoBack)
                    .help("Back (⌘← in the file list)")
                Button { model.goForward() } label: { Label("Forward", systemImage: "chevron.forward") }
                    .disabled(!model.canGoForward)
                    .help("Forward (⌘→ in the file list)")
                Button { model.goToParent() } label: { Label("Enclosing Folder", systemImage: "arrow.up") }
                    .disabled(!model.canGoToParent)
                    .help("Enclosing Folder (⌘↑ in the file list)")
            }
            ToolbarItem(placement: .primaryAction) {
                Button { model.isInspectorPresented.toggle() } label: {
                    Label("Inspector", systemImage: "sidebar.trailing")
                }
                .help(model.isInspectorPresented ? "Hide Inspector" : "Show Inspector")
            }
        }
        .sheet(isPresented: $model.isGoToFolderPresented) {
            GoToFolderSheet(model: model)
        }
        .onChange(of: model.focusRequest?.id) {
            if let pane = model.focusRequest?.pane { focusedPane = pane }
        }
    }
}

/// Hosts the AppKit outline owned by the model.
struct FileTreeView: NSViewRepresentable {
    let controller: FileTreeController

    func makeNSView(context: Context) -> NSScrollView { controller.scrollView }
    func updateNSView(_ nsView: NSScrollView, context: Context) {}
}

struct GoToFolderSheet: View {
    let model: BrowserModel
    @Environment(\.dismiss) private var dismiss
    @State private var path = ""
    @State private var error: String?
    @State private var isWorking = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Go to Folder").font(.headline)
            TextField("Path", text: $path, prompt: Text("/path, ~/path or a path relative to this folder"))
                .textFieldStyle(.roundedBorder)
                .frame(minWidth: 420)
                .onSubmit(go)
                .accessibilityLabel("Path")
            if let error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
                    .font(.callout)
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { dismiss() }
                    .keyboardShortcut(.cancelAction)
                Button("Go", action: go)
                    .keyboardShortcut(.defaultAction)
                    .disabled(path.trimmingCharacters(in: .whitespaces).isEmpty || isWorking)
            }
        }
        .padding(20)
    }

    private func go() {
        guard !isWorking else { return }
        isWorking = true
        Task {
            error = await model.goTo(path: path)
            isWorking = false
            if error == nil { dismiss() }
        }
    }
}
