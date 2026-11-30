import Foundation
import ImageIO

final class AttachmentArtwork {
    let image: CGImage?
    init(_ image: CGImage?) { self.image = image }

    static func thumbnail(bytes: Data) async -> CGImage? {
        decode(CGImageSourceCreateWithData(bytes as CFData, nil))
    }

    static func thumbnail(file: URL) async -> CGImage? {
        decode(CGImageSourceCreateWithURL(file as CFURL, nil))
    }

    private static func decode(_ source: CGImageSource?) -> CGImage? {
        guard let source else { return nil }
        let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 920]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
