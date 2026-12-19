import CoreGraphics
import Foundation
import ImageIO

/// An immutable decoded image that can cross from the loading task to the UI.
struct DecodedImage: @unchecked Sendable {
    let cgImage: CGImage
    /// Original size in pixels, after applying the file's orientation.
    let pixelWidth: Int
    let pixelHeight: Int
}

enum ImageDecodeError: Error, Equatable, Sendable {
    case undecodable
    case tooManyPixels
}

enum ImageDecoder {
    /// Decodes off the main thread, downsampled so the longest side is at most `maxPixelSize`.
    static func decode(_ data: Data, maxPixelSize: Int, maxSourcePixels: Int) throws(ImageDecodeError) -> DecodedImage {
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions), CGImageSourceGetCount(source) > 0,
              let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0
        else { throw .undecodable }

        guard width.multipliedReportingOverflow(by: height).partialValue <= maxSourcePixels else { throw .tooManyPixels }

        let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
        let swapsAxes = (5...8).contains(orientation)
        let longest = max(width, height)
        let options = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: min(longest, maxPixelSize),
        ] as CFDictionary
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options) else { throw .undecodable }
        return DecodedImage(
            cgImage: image,
            pixelWidth: swapsAxes ? height : width,
            pixelHeight: swapsAxes ? width : height
        )
    }
}
