import Foundation

/// A configured remote. The URL is shown with credentials removed.
struct GitRemote: Sendable, Equatable, Identifiable {
    let name: String
    let displayURL: String

    var id: String { name }

    /// Removes anything that could be a secret: the user-info part of web URLs (tokens are often
    /// passed as the user name), passwords in other URLs, and query strings. Local paths and
    /// `user@host:path` SSH addresses, which carry no password, stay as they are.
    static func redact(_ url: String) -> String {
        let mask = "•••"
        guard let schemeEnd = url.range(of: "://") else {
            // scp-like syntax: user@host:path. A colon before the @ would be a password.
            if let at = url.firstIndex(of: "@"), let colon = url[..<at].firstIndex(of: ":") {
                return String(url[..<colon]) + ":" + mask + String(url[at...])
            }
            return url
        }
        let scheme = url[..<schemeEnd.lowerBound].lowercased()
        let rest = url[schemeEnd.upperBound...]
        let authorityEnd = rest.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) ?? rest.endIndex
        var authority = String(rest[..<authorityEnd])
        var tail = String(rest[authorityEnd...])
        if let at = authority.lastIndex(of: "@") {
            let userInfo = authority[..<at]
            let host = authority[authority.index(after: at)...]
            if ["http", "https", "ftp", "ftps"].contains(scheme) {
                authority = mask + "@" + host
            } else if let colon = userInfo.firstIndex(of: ":") {
                authority = String(userInfo[..<colon]) + ":" + mask + "@" + String(host)
            }
        }
        if let query = tail.firstIndex(where: { $0 == "?" || $0 == "#" }) {
            tail = String(tail[..<query]) + (tail[query] == "?" ? "?" + mask : "")
        }
        return String(url[..<schemeEnd.upperBound]) + authority + tail
    }
}

/// The handful of configuration values Rastro reads, all in one `git config --get-regexp` call.
/// Reading only: Rastro never writes Git configuration.
struct GitConfigSnapshot: Sendable, Equatable {
    var remotes: [GitRemote] = []
    /// Filter drivers (clean, smudge or process commands) that must be switched off before Git
    /// compares working-tree files, because they run programs.
    var filterDrivers: [String] = []
    var isPartialClone = false

    static let command = GitCommand(
        arguments: [
            "config", "--null", "--get-regexp",
            #"^(remote\..+\.(url|promisor|partialclonefilter)|filter\..+\.(clean|smudge|process|required)|extensions\.partialclone)$"#,
        ],
        outputLimit: 256 * 1024,
        timeout: .seconds(5)
    )

    /// A no-match exit is normal. A partial or failed read can't authorize working-tree commands.
    static func parseComplete(_ output: GitOutput) -> GitConfigSnapshot? {
        guard !output.isTruncated, output.stderr.isEmpty else { return nil }
        if output.exitStatus == 1, output.stdout.isEmpty { return GitConfigSnapshot() }
        guard output.exitStatus == 0, output.stdout.last == 0,
              String(data: output.stdout, encoding: .utf8) != nil else { return nil }
        return parse(output.stdout)
    }

    /// `--null` output: each entry is `key\nvalue\0`, or `key\0` for a key without a value.
    static func parse(_ data: Data) -> GitConfigSnapshot {
        var snapshot = GitConfigSnapshot()
        var seenRemotes = Set<String>()
        var seenFilters = Set<String>()
        for record in data.split(separator: 0) {
            let text = String(decoding: record, as: UTF8.self)
            let key: String
            let value: String
            if let newline = text.firstIndex(of: "\n") {
                key = String(text[..<newline])
                value = String(text[text.index(after: newline)...])
            } else {
                key = text
                value = ""
            }
            let lowered = key.lowercased()
            if lowered == "extensions.partialclone" {
                snapshot.isPartialClone = snapshot.isPartialClone || !value.isEmpty
            } else if lowered.hasPrefix("remote."), lowered.hasSuffix(".promisor") {
                // A key without a value is true.
                snapshot.isPartialClone = snapshot.isPartialClone || ["", "true", "yes", "on", "1"].contains(value.lowercased())
            } else if lowered.hasPrefix("remote."), lowered.hasSuffix(".partialclonefilter") {
                snapshot.isPartialClone = snapshot.isPartialClone || !value.isEmpty
            } else if lowered.hasPrefix("remote."), lowered.hasSuffix(".url") {
                let name = String(key.dropFirst("remote.".count).dropLast(".url".count))
                if seenRemotes.insert(name).inserted {
                    snapshot.remotes.append(GitRemote(name: name, displayURL: GitRemote.redact(value)))
                }
            } else if lowered.hasPrefix("filter."), let lastDot = key.lastIndex(of: ".") {
                let name = String(key[key.index(key.startIndex, offsetBy: "filter.".count)..<lastDot])
                if !name.isEmpty, seenFilters.insert(name).inserted { snapshot.filterDrivers.append(name) }
            }
        }
        return snapshot
    }

    /// `-c` settings that switch every configured filter off: no clean, smudge or process command,
    /// and not required. nil when a driver name can't be written safely as `-c key=value`; callers
    /// then skip commands that would compare working-tree files.
    var filterOverrides: [String]? {
        var overrides: [String] = []
        for name in filterDrivers {
            guard !name.contains("="), !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
                return nil
            }
            overrides += ["filter.\(name).clean=", "filter.\(name).smudge=", "filter.\(name).process=", "filter.\(name).required=false"]
        }
        return overrides
    }
}
