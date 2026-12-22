import Foundation
import UniformTypeIdentifiers

/// Produces a preview for one URL. Blocking and cancellable: run it in a detached task.
enum PreviewLoader {
    struct Limits: Sendable {
        /// Text and source files are shown up to this many bytes, with a truncation notice.
        var textBytes = 2 * 1024 * 1024
        /// Larger Markdown files fall back to source view.
        var markdownRenderBytes = 1024 * 1024
        /// Larger JSON, CSV and TSV files are shown as text only.
        var structuredBytes = 2 * 1024 * 1024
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
                    return unavailable(.tooManyPixels(limit: limits.imageSourcePixels), kind: kind, size: size)
                } catch {
                    return unavailable(.undecodable, kind: kind, size: size)
                }

            case .markdown, .text, .sniff:
                let route = PreviewRouter.kind(for: target, contentType: values.contentType)
                if route == .sniff, let size, size > limits.sniffBytes {
                    let head = try SafeFileReader.read(target, limit: limits.sniffBytes)
                    if TextDecoder.sniffIsBinary(head.data) { return unavailable(.binary, kind: kind, size: size) }
                }
                let result = try SafeFileReader.read(target, limit: limits.textBytes)
                try Task.checkCancellation()
                return textContent(result.data, totalSize: result.totalSize, url: url, isMarkdown: route == .markdown, limits: limits)
                    ?? unavailable(.binary, kind: kind, size: size)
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

    /// Text or Markdown from bytes already read; nil when they are binary.
    private static func textContent(_ data: Data, totalSize: Int64, url: URL, isMarkdown: Bool, limits: Limits) -> PreviewContent? {
        let isTruncated = Int64(data.count) < totalSize
        guard let decoded = TextDecoder.decode(data, isTruncated: isTruncated) else { return nil }
        let structure = isMarkdown || isTruncated || data.count > limits.structuredBytes
            ? nil : structure(of: decoded.text, url: url)
        let text = TextPreview(
            url: url,
            text: decoded.text,
            encodingName: decoded.encodingName,
            lineStarts: TextDecoder.lineStarts(of: decoded.text),
            displayedBytes: data.count,
            totalBytes: totalSize,
            structure: structure,
            syntax: isMarkdown ? [] : syntaxTokens(decoded.text, url: url)
        )
        guard isMarkdown else { return .text(text) }
        let renderable = !isTruncated && data.count <= limits.markdownRenderBytes
        let document = renderable ? MarkdownDocument.parse(decoded.text, baseURL: url) : nil
        return .markdown(MarkdownPreview(source: text, document: document))
    }

    static let jsonExtensions: Set<String> = ["json", "geojson", "webmanifest", "har"]

    /// Colors for source code, by the file's name, extension or `#!` line.
    static func syntaxTokens(_ text: String, url: URL) -> [SyntaxToken] {
        let firstLine = text.prefix(256).prefix { $0 != "\n" && $0 != "\r" }
        guard let language = SyntaxLanguage.detect(url: url, firstLine: firstLine) else { return [] }
        return SyntaxHighlighter.tokens(in: text, language: language)
    }

    /// Whether a file named like `url` has an outline or table view.
    static func isStructured(_ url: URL) -> Bool {
        let ext = url.pathExtension.lowercased()
        return jsonExtensions.contains(ext) || ["csv", "tsv", "tab"].contains(ext)
    }

    /// The outline or table for a JSON, CSV or TSV file, by its extension.
    static func structure(of text: String, url: URL) -> TextStructure? {
        let ext = url.pathExtension.lowercased()
        if jsonExtensions.contains(ext) {
            do throws(JSONParseError) {
                return .json(try JSONDocument.parse(text))
            } catch {
                return error == .cancelled ? nil : .invalidJSON(error)
            }
        }
        guard let delimiter = CSVParser.delimiter(for: url, sample: text.prefix(CSVParser.sniffedByteLimit)) else { return nil }
        let table = CSVParser.parse(text, delimiter: delimiter)
        return Task.isCancelled ? nil : .table(table)
    }

    /// How many bytes of a file named like `url` a preview needs, or nil when there's no preview
    /// for that type. Used before reading a file from Git, which has no file on disk to inspect.
    static func byteLimit(for url: URL, limits: Limits = .standard) -> Int? {
        switch PreviewRouter.kind(for: url, contentType: UTType(filenameExtension: url.pathExtension)) {
        case .unsupported: nil
        case .pdf: Int(limits.pdfBytes)
        case .image: Int(limits.imageBytes)
        case .markdown, .text, .sniff: limits.textBytes
        }
    }

    /// A preview of bytes already in memory, such as a file as committed in Git. `url` names the
    /// file (its type comes from the extension); `totalSize` is larger than `data` when it was cut short.
    static func content(of data: Data, totalSize: Int64, url: URL, limits: Limits = .standard) -> PreviewContent {
        let type = UTType(filenameExtension: url.pathExtension)
        let kind = type?.localizedDescription
        let name = url.lastPathComponent
        func unavailable(_ reason: UnavailablePreview.Reason) -> PreviewContent {
            .unavailable(UnavailablePreview(url: url, name: name, kind: kind, size: totalSize > 0 ? totalSize : nil, reason: reason))
        }
        let isTruncated = Int64(data.count) < totalSize
        switch PreviewRouter.kind(for: url, contentType: type) {
        case .unsupported:
            return unavailable(.unsupportedType)
        case .pdf:
            guard !isTruncated else { return unavailable(.tooLarge(limit: limits.pdfBytes)) }
            return .pdf(PDFPreview(url: url, data: data))
        case .image:
            guard !isTruncated else { return unavailable(.tooLarge(limit: limits.imageBytes)) }
            do {
                let image = try ImageDecoder.decode(data, maxPixelSize: limits.imageDisplayPixels, maxSourcePixels: limits.imageSourcePixels)
                return .image(ImagePreview(url: url, image: image, fileSize: totalSize))
            } catch .tooManyPixels {
                return unavailable(.tooManyPixels(limit: limits.imageSourcePixels))
            } catch {
                return unavailable(.undecodable)
            }
        case .markdown, .text, .sniff:
            let route = PreviewRouter.kind(for: url, contentType: type)
            return textContent(data, totalSize: totalSize, url: url, isMarkdown: route == .markdown, limits: limits)
                ?? unavailable(.binary)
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
