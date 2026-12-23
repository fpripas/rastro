import Foundation

struct TextPreview: Sendable, Identifiable {
    let id = UUID()
    let url: URL
    let text: String
    let encodingName: String
    let lineStarts: [Int]
    let displayedBytes: Int
    let totalBytes: Int64
    /// JSON or CSV parsed for the structured view; nil for other text, or a file cut short.
    var structure: TextStructure?
    /// Syntax colors for source code; empty when the language isn't known.
    var syntax: [SyntaxToken] = []
    /// For a committed file, the whole file with what the commit changed marked, removed lines
    /// included; shown in place of the plain text. nil when there is nothing to mark.
    var changes: DiffPreview?

    var isTruncated: Bool { Int64(displayedBytes) < totalBytes }
    var lineCount: Int { lineStarts.count }
}

/// What a structured view shows for a data file.
enum TextStructure: Sendable {
    case json(JSONNode)
    /// The file is named as JSON but isn't valid JSON; the source is shown with the error.
    case invalidJSON(JSONParseError)
    case table(CSVTable)
}

struct MarkdownPreview: Sendable, Identifiable {
    var id: UUID { source.id }
    var source: TextPreview
    /// nil when the file is too large (or truncated) to render; the source is shown instead.
    let document: MarkdownDocument?
}

struct ImagePreview: Sendable, Identifiable {
    let id = UUID()
    let url: URL
    let image: DecodedImage
    let fileSize: Int64
}

struct PDFPreview: Sendable, Identifiable {
    let id = UUID()
    let url: URL
    let data: Data
}

struct DirectorySummary: Sendable, Identifiable {
    let id = UUID()
    let url: URL
    let name: String
    let kind: String
    let isPackage: Bool
    let modified: Date?
}

struct UnavailablePreview: Sendable, Identifiable {
    enum Reason: Equatable, Sendable {
        case missing
        case permissionDenied
        case notDownloaded
        case binary
        case tooLarge(limit: Int64)
        /// The image's dimensions exceed what Rastro decodes, whatever its file size.
        case tooManyPixels(limit: Int)
        case unsupportedType
        case undecodable
        case specialFile(String)
        case brokenLink(destination: String?)
        case readError(String)
    }

    let id = UUID()
    let url: URL
    let name: String
    let kind: String?
    let size: Int64?
    let reason: Reason

    var title: String {
        switch reason {
        case .missing: String(localized: "Item Not Found")
        case .permissionDenied: String(localized: "No Permission")
        case .notDownloaded: String(localized: "Not Downloaded")
        case .binary: String(localized: "Binary File")
        case .tooLarge: String(localized: "File Too Large to Preview")
        case .tooManyPixels: String(localized: "Image Too Large to Preview")
        case .unsupportedType: String(localized: "No Preview Available")
        case .undecodable: String(localized: "Can’t Decode File")
        case .specialFile: String(localized: "Special File")
        case .brokenLink: String(localized: "Broken Link")
        case .readError: String(localized: "Can’t Read File")
        }
    }

    var message: String {
        switch reason {
        case .missing:
            String(localized: "This item no longer exists. It may have been moved or deleted.")
        case .permissionDenied:
            String(localized: "Rastro doesn’t have permission to read this item. Access is managed in System Settings › Privacy & Security.")
        case .notDownloaded:
            String(localized: "This file is stored in the cloud and isn’t on this Mac. Rastro doesn’t download files automatically.")
        case .binary:
            String(localized: "This file contains binary data that can’t be shown as text.")
        case .tooLarge(let limit):
            String(localized: "Previews are limited to \(ByteCountFormatter.string(fromByteCount: limit, countStyle: .file)) for this type of file.")
        case .tooManyPixels(let limit):
            String(localized: "Images are previewed up to \((Double(limit) / 1_000_000).formatted(.number.precision(.fractionLength(0...1)))) megapixels.")
        case .unsupportedType:
            String(localized: "Rastro can’t preview this type of file.")
        case .undecodable:
            String(localized: "The file’s contents couldn’t be decoded.")
        case .specialFile(let kind):
            String(localized: "This is a \(kind). Rastro doesn’t read special files.")
        case .brokenLink(let destination):
            if let destination {
                String(localized: "This symbolic link points to “\(destination)”, which doesn’t exist.")
            } else {
                String(localized: "This symbolic link points to an item that doesn’t exist.")
            }
        case .readError(let description):
            description
        }
    }

    var symbolName: String {
        switch reason {
        case .missing: "questionmark.folder"
        case .permissionDenied: "lock"
        case .notDownloaded: "icloud.and.arrow.down"
        case .binary, .unsupportedType, .undecodable: "doc"
        case .tooLarge, .tooManyPixels: "doc.badge.ellipsis"
        case .specialFile: "gearshape"
        case .brokenLink: "link"
        case .readError: "exclamationmark.triangle"
        }
    }
}

enum PreviewContent: Sendable {
    case directory(DirectorySummary)
    case markdown(MarkdownPreview)
    case text(TextPreview)
    case image(ImagePreview)
    case pdf(PDFPreview)
    case unavailable(UnavailablePreview)

    var url: URL {
        switch self {
        case .directory(let value): value.url
        case .markdown(let value): value.source.url
        case .text(let value): value.url
        case .image(let value): value.url
        case .pdf(let value): value.url
        case .unavailable(let value): value.url
        }
    }

    /// Whether the selected file can be observed for changes by other processes.
    var isObservableFile: Bool {
        switch self {
        case .markdown, .text, .image, .pdf: true
        case .unavailable(let value):
            switch value.reason {
            case .binary, .undecodable, .unsupportedType, .tooLarge, .tooManyPixels: true
            default: false
            }
        case .directory: false
        }
    }
}
