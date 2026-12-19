import Foundation
import UniformTypeIdentifiers

/// Produces a preview for one URL. Blocking and cancellable: run it in a detached task.
enum PreviewLoader {
    struct Limits: Sendable {
        /// Text and source files are shown up to this many bytes, with a truncation notice.
        var textBytes = 2 * 1024 * 1024
        /// Larger Markdown files fall back to source view.
        var markdownRenderBytes = 1024 * 1024
        /// Bytes read to decide whether an unknown file is text.
        var sniffBytes = 64 * 1024
        var imageBytes: Int64 = 100 * 1024 * 1024
        var imageSourcePixels = 200_000_000
        var imageDisplayPixels = 4096
        var pdfBytes: Int64 = 200 * 1024 * 1024

        static let standard = Limits()
    }

    private static let keys: Set<URLResourceKey> = [
        .nameKey, .fileResourceTypeKey, .isDirectoryKey, .isPackageKey, .contentTypeKey, .fileSizeKey,
        .localizedTypeDescriptionKey, .contentModificationDateKey, .isUbiquitousItemKey,
        .ubiquitousItemDownloadingStatusKey,
    ]

    static func load(_ url: URL, limits: Limits = .standard) -> PreviewContent {
        let state = Performance.signposter.beginInterval("Load Preview")
        defer { Performance.signposter.endInterval("Load Preview", state) }
        return makePreview(url, limits: limits)
    }

    private static func makePreview(_ url: URL, limits: Limits) -> PreviewContent {
        var logical = url
        logical.removeAllCachedResourceValues()
        let name = logical.lastPathComponent.isEmpty ? logical.pathKey : logical.lastPathComponent

        func unavailable(_ reason: UnavailablePreview.Reason, kind: String? = nil, size: Int64? = nil) -> PreviewContent {
            .unavailable(UnavailablePreview(url: url, name: name, kind: kind, size: size, reason: reason))
        }

        guard let linkValues = try? logical.resourceValues(forKeys: [.isSymbolicLinkKey]) else {
            return unavailable(.missing)
        }
        var target = logical
        if linkValues.isSymbolicLink == true {
            target = logical.resolvingSymlinksInPath()
            if target.pathKey == logical.pathKey || (try? target.checkResourceIsReachable()) != true {
                let destination = try? FileManager.default.destinationOfSymbolicLink(atPath: logical.pathKey)
                return unavailable(.brokenLink(destination: destination), kind: String(localized: "Symbolic link"))
            }
        }

        let values: URLResourceValues
        do {
            values = try target.resourceValues(forKeys: keys)
        } catch {
            return unavailable(DirectoryReadError(error) == .permissionDenied ? .permissionDenied : .missing)
        }
        let kind = values.localizedTypeDescription
        let size = values.fileSize.map(Int64.init)

        if values.isDirectory == true {
            return .directory(DirectorySummary(
                url: url,
                name: name,
                kind: kind ?? String(localized: "Folder"),
                isPackage: values.isPackage ?? false,
                modified: values.contentModificationDate
            ))
        }
        if let type = values.fileResourceType, type != .regular {
            return unavailable(.specialFile(specialFileName(type)), kind: kind)
        }
        if values.isUbiquitousItem == true, let status = values.ubiquitousItemDownloadingStatus, status != .current {
            return unavailable(.notDownloaded, kind: kind, size: size)
        }

        do {
            switch PreviewRouter.kind(for: target, contentType: values.contentType) {
            case .unsupported:
                return unavailable(.unsupportedType, kind: kind, size: size)

            case .pdf:
                if let size, size > limits.pdfBytes { return unavailable(.tooLarge(limit: limits.pdfBytes), kind: kind, size: size) }
                let result = try SafeFileReader.read(target, limit: Int(limits.pdfBytes))
                return .pdf(PDFPreview(url: url, data: result.data))

            case .image:
                if let size, size > limits.imageBytes { return unavailable(.tooLarge(limit: limits.imageBytes), kind: kind, size: size) }
                let result = try SafeFileReader.read(target, limit: Int(limits.imageBytes))
                try Task.checkCancellation()
                do {
                    let image = try ImageDecoder.decode(result.data, maxPixelSize: limits.imageDisplayPixels, maxSourcePixels: limits.imageSourcePixels)
                    return .image(ImagePreview(url: url, image: image, fileSize: result.totalSize))
                } catch .tooManyPixels {
                    return unavailable(.tooLarge(limit: limits.imageBytes), kind: kind, size: size)
                } catch {
                    return unavailable(.undecodable, kind: kind, size: size)
                }

            case .markdown, .text, .sniff:
                let route = PreviewRouter.kind(for: target, contentType: values.contentType)
                if route == .sniff, let size, size > limits.sniffBytes {
                    let head = try SafeFileReader.read(target, limit: limits.sniffBytes)
                    if TextDecoder.looksBinary(head.data) { return unavailable(.binary, kind: kind, size: size) }
                }
                let result = try SafeFileReader.read(target, limit: limits.textBytes)
                try Task.checkCancellation()
                guard let decoded = TextDecoder.decode(result.data, isTruncated: result.isTruncated) else {
                    return unavailable(.binary, kind: kind, size: size)
                }
                let text = TextPreview(
                    url: url,
                    text: decoded.text,
                    encodingName: decoded.encodingName,
                    lineStarts: TextDecoder.lineStarts(of: decoded.text),
                    displayedBytes: result.data.count,
                    totalBytes: result.totalSize
                )
                guard route == .markdown else { return .text(text) }
                let renderable = !result.isTruncated && result.data.count <= limits.markdownRenderBytes
                let document = renderable ? MarkdownDocument.parse(decoded.text, baseURL: url) : nil
                return .markdown(MarkdownPreview(source: text, document: document))
            }
        } catch let error as FileReadError {
            switch error {
            case .missing: return unavailable(.missing)
            case .permissionDenied: return unavailable(.permissionDenied, kind: kind, size: size)
            case .notDownloaded: return unavailable(.notDownloaded, kind: kind, size: size)
            case .notRegularFile: return unavailable(.specialFile(String(localized: "special file")), kind: kind)
            case .cancelled: return unavailable(.readError(String(localized: "Cancelled.")), kind: kind, size: size)
            case .io(let code): return unavailable(.readError(String(cString: strerror(code))), kind: kind, size: size)
            }
        } catch {
            return unavailable(.readError(String(localized: "Cancelled.")), kind: kind, size: size)
        }
    }

    private static func specialFileName(_ type: URLFileResourceType) -> String {
        switch type {
        case .namedPipe: String(localized: "named pipe")
        case .socket: String(localized: "socket")
        case .characterSpecial: String(localized: "character device")
        case .blockSpecial: String(localized: "block device")
        default: String(localized: "special file")
        }
    }
}
