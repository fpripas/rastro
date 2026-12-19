import Foundation

/// A starting point in the navigation pane. URLs are discovered, never assumed.
struct Location: Hashable, Sendable, Identifiable {
    enum Kind: Hashable, Sendable {
        case home, startupVolume, desktop, documents, downloads, iCloudDrive
        case volume(isRemovable: Bool, isLocal: Bool)
    }

    let url: URL
    let name: String
    let kind: Kind

    var id: String { url.pathKey }

    var symbolName: String {
        switch kind {
        case .home: "house"
        case .startupVolume: "internaldrive"
        case .desktop: "menubar.dock.rectangle"
        case .documents: "doc"
        case .downloads: "arrow.down.circle"
        case .iCloudDrive: "icloud"
        case .volume(let removable, let local): !local ? "server.rack" : removable ? "externaldrive" : "internaldrive"
        }
    }

    var item: FileItem {
        FileItem(url: url, name: name, isDirectory: true)
    }
}

enum LocationsProvider {
    /// Home, the startup volume, Desktop, Documents, Downloads, iCloud Drive (if present), then
    /// other mounted volumes. Blocking but cheap (a few stats); call off the main thread.
    static func discover(fileManager: FileManager = .default) -> [Location] {
        var result: [Location] = []
        var seen = Set<String>()

        func add(_ url: URL?, _ name: String, _ kind: Location.Kind) {
            guard let url else { return }
            var isDirectory: ObjCBool = false
            guard fileManager.fileExists(atPath: url.pathKey, isDirectory: &isDirectory), isDirectory.boolValue else { return }
            guard seen.insert(url.pathKey).inserted else { return }
            result.append(Location(url: url, name: name, kind: kind))
        }

        let home = fileManager.homeDirectoryForCurrentUser
        add(home, String(localized: "Home"), .home)

        let root = URL(filePath: "/", directoryHint: .isDirectory)
        let rootName = (try? root.resourceValues(forKeys: [.volumeLocalizedNameKey]))?.volumeLocalizedName
        add(root, rootName ?? String(localized: "Startup Disk"), .startupVolume)

        add(fileManager.urls(for: .desktopDirectory, in: .userDomainMask).first, String(localized: "Desktop"), .desktop)
        add(fileManager.urls(for: .documentDirectory, in: .userDomainMask).first, String(localized: "Documents"), .documents)
        add(fileManager.urls(for: .downloadsDirectory, in: .userDomainMask).first, String(localized: "Downloads"), .downloads)

        // iCloud Drive's local root, shown only when it exists for this user.
        add(home.appending(path: "Library/Mobile Documents/com~apple~CloudDocs", directoryHint: .isDirectory),
            String(localized: "iCloud Drive"), .iCloudDrive)

        let keys: [URLResourceKey] = [.volumeLocalizedNameKey, .volumeIsBrowsableKey, .volumeIsRemovableKey, .volumeIsEjectableKey, .volumeIsLocalKey]
        let volumes = fileManager.mountedVolumeURLs(includingResourceValuesForKeys: keys, options: [.skipHiddenVolumes]) ?? []
        var others: [Location] = []
        for volume in volumes where volume.pathKey != "/" && !volume.isDescendant(of: URL(filePath: "/System")) {
            guard let values = try? volume.resourceValues(forKeys: Set(keys)), values.volumeIsBrowsable != false else { continue }
            guard seen.insert(volume.pathKey).inserted else { continue }
            let removable = (values.volumeIsRemovable ?? false) || (values.volumeIsEjectable ?? false)
            others.append(Location(
                url: volume,
                name: values.volumeLocalizedName ?? volume.lastPathComponent,
                kind: .volume(isRemovable: removable, isLocal: values.volumeIsLocal ?? true)
            ))
        }
        others.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return result + others
    }
}
