import AppKit

/// What a click on a link in rendered Markdown does. Links act only on an explicit click: web and
/// mail links open in the default app, `#fragment` links scroll within the document, and links to
/// local files open inside Rastro, building the document trail. Other schemes are ignored.
@MainActor
enum LinkPolicy {
    enum Action: Equatable {
        case openExternally(URL)
        /// A heading or anchor in the document being shown; empty for the top.
        case scrollToFragment(String)
        /// Another local file or folder.
        case follow(URL)
        case ignore
    }

    static func action(for url: URL, documentURL: URL) -> Action {
        switch url.scheme?.lowercased() {
        case "http", "https", "mailto":
            return .openExternally(url)
        case "file":
            if url.pathKey == documentURL.pathKey {
                return .scrollToFragment(url.fragment(percentEncoded: false) ?? "")
            }
            return .follow(url)
        default:
            return .ignore
        }
    }

    static func follow(_ url: URL, from documentURL: URL, model: BrowserModel, textView: MarkdownTextView) {
        switch action(for: url, documentURL: documentURL) {
        case .openExternally(let url):
            NSWorkspace.shared.open(url)
        case .scrollToFragment(let fragment):
            model.dismissLinkMessage()
            if !textView.scrollToFragment(fragment) {
                model.showLinkMessage(missingAnchorMessage(fragment))
            }
        case .follow(let url):
            Task { await model.followLink(url, from: documentURL) }
        case .ignore:
            break
        }
    }

    static func missingAnchorMessage(_ fragment: String) -> String {
        String(localized: "There’s no heading or anchor “\(fragment)” in this document.")
    }
}
