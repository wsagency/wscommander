import AppKit
import ImageIO
import WscommanderCore

package struct ListerDecodedImage: Sendable {
    package let pixels: CGImage
    package let width: Int
    package let height: Int
}

/// Only one ImageIO decode can be active. A cancelled decode that has already entered ImageIO
/// can finish, but new requests cannot stack decoder allocations while it runs.
package actor ListerImageDecoder {
    package static let shared = ListerImageDecoder()
    private static let maximumFileSize = 64 * 1024 * 1024
    private static let maximumSourcePixels = 64_000_000
    private static let maximumSourceSide = 32_768
    private static let maximumPreviewSide = 4_096
    // ImageIO receives bytes from the open descriptor. Restrict it to raster types that do
    // not refer to external resources (in particular, do not render SVG through AppKit).
    private static let rasterTypes: Set<String> = [
        "public.jpeg", "public.png", "com.compuserve.gif", "public.heic", "public.heics", "public.heif",
        "public.tiff", "com.microsoft.bmp", "org.webmproject.webp", "com.microsoft.ico",
        "com.apple.icns", "public.avif", "public.avis", "public.jpeg-2000", "public.jpeg-xl",
        "com.adobe.photoshop-image", "com.truevision.tga-image", "com.ilm.openexr-image",
        "public.pbm", "com.microsoft.dds"
    ]

    package enum DecodeError: LocalizedError {
        case tooLarge
        case unreadable

        package var errorDescription: String? {
            switch self {
            case .tooLarge:
                String(localized: "This image exceeds the preview size limit.", comment: "Lister status when image dimensions or encoded size exceed the preview limit.")
            case .unreadable:
                String(localized: "Unable to decode image.", comment: "Status for an unreadable or unsupported raster image.")
            }
        }
    }

    package func decode(_ reader: PagedFileReader) throws -> ListerDecodedImage {
        try Task.checkCancellation()
        guard reader.fileSize <= Self.maximumFileSize else { throw DecodeError.tooLarge }
        let data = try reader.read(offset: 0, count: Int(reader.fileSize))
        guard data.count == reader.fileSize else { throw DecodeError.unreadable }
        return try decode(data: data)
    }

    func decode(data: Data, maxBytes: Int = ListerImageDecoder.maximumFileSize,
                maxPreviewSide: Int = ListerImageDecoder.maximumPreviewSide) throws -> ListerDecodedImage {
        try Task.checkCancellation()
        guard data.count <= maxBytes else { throw DecodeError.tooLarge }
        let boundedSide = min(Self.maximumPreviewSide, max(1, maxPreviewSide))
        let sourceOptions = [kCGImageSourceShouldCache: false] as CFDictionary
        guard let source = CGImageSourceCreateWithData(data as CFData, sourceOptions),
              let type = CGImageSourceGetType(source), Self.rasterTypes.contains(type as String) else {
            throw DecodeError.unreadable
        }
        let index = CGImageSourceGetPrimaryImageIndex(source)
        guard let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any],
              let width = properties[kCGImagePropertyPixelWidth] as? Int,
              let height = properties[kCGImagePropertyPixelHeight] as? Int,
              width > 0, height > 0 else { throw DecodeError.unreadable }
        guard width <= Self.maximumSourceSide, height <= Self.maximumSourceSide,
              width <= Self.maximumSourcePixels / height else { throw DecodeError.tooLarge }
        try Task.checkCancellation()
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: min(boundedSide, max(width, height)),
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let pixels = CGImageSourceCreateThumbnailAtIndex(source, index, thumbnailOptions as CFDictionary),
              CGImageSourceGetStatusAtIndex(source, index) == .statusComplete,
              (1...boundedSide).contains(pixels.width),
              (1...boundedSide).contains(pixels.height),
              pixels.bytesPerRow <= (128 * 1024 * 1024) / pixels.height else { throw DecodeError.unreadable }
        try Task.checkCancellation()
        let orientation = properties[kCGImagePropertyOrientation] as? UInt32 ?? 1
        let rotated = (5...8).contains(orientation)
        return ListerDecodedImage(pixels: pixels, width: rotated ? height : width, height: rotated ? width : height)
    }
}
