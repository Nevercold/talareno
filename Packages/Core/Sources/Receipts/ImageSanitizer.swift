// SPDX-License-Identifier: MPL-2.0

import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

public enum ReceiptError: Error, Equatable, Sendable {
    case unsupportedFormat
    case tooLarge(limit: Int)
    case decodingFailed
    case encodingFailed
}

/// Prepares receipt files before they are stored or shared (docs/architecture.md):
/// - only JPEG/PNG/HEIC images and PDFs are accepted,
/// - images are decoded with the system decoder, limited in size, re-encoded as HEIC/JPEG
///   **without any metadata** (EXIF, GPS, camera data) – re-encoding also drops anything a
///   crafted file might carry besides the pixels,
/// - PDFs are kept as they are but size-limited (rendered only through PDFKit/Quick Look).
public enum ImageSanitizer {
    public static let maximumInputBytes = 25 * 1024 * 1024
    public static let maximumPixelDimension = 2000
    /// Guards against decompression bombs (e.g. 50 000 × 50 000 px PNG).
    public static let maximumSourcePixels = 100_000_000

    public struct Result: Sendable {
        public let data: Data
        public let contentType: UTType
        public let pixelWidth: Int
        public let pixelHeight: Int
    }

    public static func sanitize(_ data: Data, preferHEIC: Bool = true) throws -> Result {
        guard data.count <= maximumInputBytes else { throw ReceiptError.tooLarge(limit: maximumInputBytes) }

        if isPDF(data) {
            return Result(data: data, contentType: .pdf, pixelWidth: 0, pixelHeight: 0)
        }

        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary),
              let typeIdentifier = CGImageSourceGetType(source) as String?,
              let type = UTType(typeIdentifier),
              [UTType.jpeg, .png, .heic, .heif].contains(where: { type.conforms(to: $0) })
        else { throw ReceiptError.unsupportedFormat }

        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0, width * height <= maximumSourcePixels
        else { throw ReceiptError.decodingFailed }

        // Thumbnail API decodes downsampled and applies the EXIF orientation to the pixels.
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(max(width, height), maximumPixelDimension),
            kCGImageSourceShouldCacheImmediately: true,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw ReceiptError.decodingFailed
        }
        return try encode(image, preferHEIC: preferHEIC)
    }

    /// Small preview (~20 KB) for lists, synced eagerly.
    public static func thumbnail(_ data: Data, maxPixel: Int = 256) throws -> Data {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { throw ReceiptError.decodingFailed }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixel,
        ]
        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { throw ReceiptError.decodingFailed }
        return try encode(image, preferHEIC: false, quality: 0.6).data
    }

    static func encode(_ image: CGImage, preferHEIC: Bool, quality: Double = 0.75) throws -> Result {
        for type in preferHEIC ? [UTType.heic, .jpeg] : [.jpeg] {
            let output = NSMutableData()
            guard let destination = CGImageDestinationCreateWithData(output, type.identifier as CFString, 1, nil) else { continue }
            // No metadata dictionary is passed → no EXIF/GPS/TIFF properties are written.
            CGImageDestinationAddImage(destination, image, [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
            if CGImageDestinationFinalize(destination) {
                return Result(data: output as Data, contentType: type, pixelWidth: image.width, pixelHeight: image.height)
            }
        }
        throw ReceiptError.encodingFailed
    }

    static func isPDF(_ data: Data) -> Bool {
        data.prefix(5) == Data("%PDF-".utf8)
    }
}
