import Foundation
import ImageIO
import UniformTypeIdentifiers

enum PreviewKind: Equatable, Sendable {
    case markdown
    case text
    case image
    case pdf
    /// Unknown or ambiguous type: inspect the first bytes and show text if it is text.
    case sniff
    /// A known non-text type with no built-in preview (archives, media, executables…).
    case unsupported
}

/// Chooses a preview from the file's type, without reading it.
enum PreviewRouter {
    static let markdownExtensions: Set<String> = ["md", "markdown", "mdown", "mkd", "mkdn", "mdwn", "mdtxt", "mdtext"]

    /// Extensions that the system maps to non-text types but are usually source code.
    /// Sniffing still guards against real binary files (".ts" can also be MPEG transport stream).
    static let sniffExtensions: Set<String> = ["ts", "mts", "cts", "m", "pl", "rs", "go"]

    private static let decodableImageTypes: Set<String> = {
        Set((CGImageSourceCopyTypeIdentifiers() as? [String]) ?? [])
    }()

    static func kind(for url: URL, contentType: UTType?) -> PreviewKind {
        let ext = url.pathExtension.lowercased()
        if markdownExtensions.contains(ext) { return .markdown }
        if sniffExtensions.contains(ext) { return .sniff }
        guard let type = contentType else { return .sniff }

        if let markdown = UTType("net.daringfireball.markdown"), type.conforms(to: markdown) { return .markdown }
        if type.conforms(to: .pdf) { return .pdf }
        // SVG is XML that may reference external resources; show its source.
        if type.conforms(to: .svg) { return .text }
        if type.conforms(to: .image) {
            return decodableImageTypes.contains(type.identifier) ? .image : .unsupported
        }
        // Property lists may be binary; let the bytes decide.
        if type.conforms(to: .propertyList) { return .sniff }
        if type.conforms(to: .text) || type.conforms(to: .sourceCode) || type.conforms(to: .script)
            || type.conforms(to: .json) || type.conforms(to: .xml) || type.conforms(to: .yaml) {
            return .text
        }
        let binaryFamilies: [UTType] = [.archive, .audiovisualContent, .executable, .diskImage, .font, .database, .bundle, .application]
        if binaryFamilies.contains(where: { type.conforms(to: $0) }) { return .unsupported }
        return .sniff
    }
}
