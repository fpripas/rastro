import SwiftUI

/// One window, three areas: navigation (left), preview (middle, most of the width), inspector (right),
/// with a status bar under the preview and inspector.
struct ContentView: View {
    @Bindable var model: BrowserModel
    @FocusState private var focusedPane: Pane?

    var body: some View {
        browser
            .sheet(isPresented: $model.isGoToFolderPresented) {
                GoToFolderSheet(model: model)
            }
            .onChange(of: model.focusRequest?.id) {
                if let pane = model.focusRequest?.pane { focusedPane = pane }
            }
    }

    private var browser: some View {
        NavigationSplitView(columnVisibility: $model.columnVisibility) {
            VStack(spacing: 0) {
                NavigationBar(model: model)
                Divider()
                FileTreeView(controller: model.tree)
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 240, max: 480)
        } detail: {
            VStack(spacing: 0) {
                PreviewPane(model: model, focusedPane: $focusedPane)
                    .inspector(isPresented: $model.isInspectorPresented) {
                        InspectorPane(model: model, focusedPane: $focusedPane)
                            .inspectorColumnWidth(min: 220, ideal: 280, max: 480)
                    }
                if model.isStatusBarVisible {
                    StatusBar(model: model)
                }
            }
        }
        .navigationTitle(model.title)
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
    }
}

/// Locations, Home and Pinned, one click away wherever the window has gone, and Collapse All at the
/// end. The button for where the window is shows as selected. In a narrow pane the buttons drop
/// their icons, then all titles but the selected one's.
struct NavigationBar: View {
    let model: BrowserModel

    var body: some View {
        ViewThatFits(in: .horizontal) {
            buttons { _ in .titleAndIcon }
            buttons { _ in .title }
            buttons { $0 ? .title : .icon }
            buttons { _ in .icon }
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 6)
    }

    private func buttons(style: (_ isSelected: Bool) -> ShortcutButton.Style) -> some View {
        let current = model.currentShortcut
        return HStack(spacing: 4) {
            ShortcutButton(title: "Locations", systemImage: "desktopcomputer", isSelected: current == .locations,
                           style: style(current == .locations), help: "Show Locations") { model.goToLocations() }
            ShortcutButton(title: "Home", systemImage: "house", isSelected: current == .home,
                           style: style(current == .home), help: "Go to your home folder (⇧⌘H)") { model.goHome() }
            ShortcutButton(title: "Pinned", systemImage: "pin", isSelected: current == .pinned,
                           style: style(current == .pinned), help: "Show pinned Git folders") { model.goToPinned() }
            Spacer(minLength: 0)
            ShortcutButton(title: "Collapse All Folders", systemImage: "rectangle.compress.vertical", isSelected: false,
                           style: .icon, help: "Collapse All Folders") { model.tree.collapseAllFolders() }
        }
    }
}

private struct ShortcutButton: View {
    /// With the icon alone, VoiceOver still reads the title.
    enum Style { case titleAndIcon, title, icon }

    let title: LocalizedStringKey
    let systemImage: String
    let isSelected: Bool
    let style: Style
    let help: LocalizedStringKey
    let action: () -> Void
    @State private var isHovered = false

    var body: some View {
        Button(action: action) {
            label
                .font(.callout.weight(isSelected ? .semibold : .regular))
                .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .lineLimit(1)
                .padding(.horizontal, style == .title ? 6 : 8)
                .padding(.vertical, 4)
                .background(
                    RoundedRectangle(cornerRadius: 6)
                        .fill(isSelected ? AnyShapeStyle(.tint.opacity(0.15)) : AnyShapeStyle(.quaternary.opacity(isHovered ? 1 : 0)))
                )
                .contentShape(RoundedRectangle(cornerRadius: 6))
        }
        .buttonStyle(.plain)
        .onHover { isHovered = $0 }
        .help(help)
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    @ViewBuilder private var label: some View {
        let label = Label(title, systemImage: systemImage)
        switch style {
        case .titleAndIcon: label.labelStyle(.titleAndIcon)
        case .title: label.labelStyle(.titleOnly)
        case .icon: label.labelStyle(.iconOnly)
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
