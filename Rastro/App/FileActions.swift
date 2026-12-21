import AppKit
import UniformTypeIdentifiers

/// The apps that can open an item, as Launch Services reports them.
struct OpenWithApplications: Sendable, Equatable {
    /// The app that opens the item when it is double-clicked in Finder.
    let defaultApp: URL?
    /// Other apps that can open it, by name, without the default app.
    let others: [URL]

    static let none = OpenWithApplications(defaultApp: nil, others: [])

    var isEmpty: Bool { defaultApp == nil && others.isEmpty }

    /// Blocking: asks Launch Services, which may look at the item's type. Call off the main thread.
    /// Apps themselves get no list, so Open With never launches the item it describes.
    static func load(for url: URL) -> OpenWithApplications {
        let type = (try? url.resourceValues(forKeys: [.contentTypeKey]))?.contentType
        if let type, type.conforms(to: .application) || type.conforms(to: .applicationBundle) { return .none }
        let workspace = NSWorkspace.shared
        let defaultApp = workspace.urlForApplication(toOpen: url)
        var seen = Set(defaultApp.map { [$0.pathKey] } ?? [])
        let others = workspace.urlsForApplications(toOpen: url)
            .filter { seen.insert($0.pathKey).inserted }
            .sorted { FileActions.name(of: $0).localizedStandardCompare(FileActions.name(of: $1)) == .orderedAscending }
        return OpenWithApplications(defaultApp: defaultApp, others: others)
    }
}

/// Reveal in Finder and Open With. Only ever run from a button or menu item the user chose.
@MainActor
enum FileActions {
    static func reveal(_ url: URL) {
        NSWorkspace.shared.activateFileViewerSelecting([url])
    }

    static func open(_ url: URL, with app: URL) {
        NSWorkspace.shared.open([url], withApplicationAt: app, configuration: NSWorkspace.OpenConfiguration()) { _, error in
            guard let error else { return }
            Task { @MainActor in
                let alert = NSAlert(error: error)
                alert.runModal()
            }
        }
    }

    nonisolated static func name(of app: URL) -> String {
        let name = FileManager.default.displayName(atPath: app.path(percentEncoded: false))
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }

    static func icon(of app: URL) -> NSImage {
        let icon = NSWorkspace.shared.icon(forFile: app.path(percentEncoded: false))
        icon.size = NSSize(width: 16, height: 16)
        return icon
    }

    /// Menu items for Open With: the default app first, marked as such, then the others.
    static func openWithItems(for url: URL, applications: OpenWithApplications) -> [NSMenuItem] {
        var items: [NSMenuItem] = []
        if let app = applications.defaultApp {
            items.append(OpenWithMenuItem(url: url, app: app, title: String(localized: "\(name(of: app)) (default)")))
            if !applications.others.isEmpty { items.append(.separator()) }
        }
        for app in applications.others {
            items.append(OpenWithMenuItem(url: url, app: app, title: name(of: app)))
        }
        return items
    }
}

/// An Open With item that knows its document and app.
@MainActor
final class OpenWithMenuItem: NSMenuItem {
    let documentURL: URL
    let appURL: URL

    init(url: URL, app: URL, title: String) {
        documentURL = url
        appURL = app
        super.init(title: title, action: #selector(open(_:)), keyEquivalent: "")
        target = self
        image = FileActions.icon(of: app)
    }

    required init(coder: NSCoder) { fatalError("init(coder:) is not used") }

    @objc private func open(_ sender: Any?) {
        FileActions.open(documentURL, with: appURL)
    }
}
