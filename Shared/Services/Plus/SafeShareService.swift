import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Step 12 (Plus): Safe Share privacy stripper.
/// Creates a temporary copy of an image by decoding pixels and re-encoding with only display orientation,
/// stripping GPS, EXIF, TIFF, IPTC, XMP, MakerNotes, PNG text chunks, and embedded thumbnails.
/// Zero external dependencies (`ImageIO`).
enum SafeShareService {
    enum SafeShareError: LocalizedError {
        case unreadableImage
        case writeFailed

        var errorDescription: String? {
            switch self {
            case .unreadableImage: return "Couldn't read this photo to remove metadata."
            case .writeFailed: return "Couldn't create a privacy-stripped copy to share."
            }
        }
    }

    /// Writes a metadata-stripped copy of `sourceURL` to `destinationURL`, stripping GPS, EXIF, TIFF, IPTC,
    /// XMP, PNG text chunks, and embedded thumbnails while preserving display orientation and color space.
    static func stripMetadata(from sourceURL: URL, to destinationURL: URL) throws {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let type = CGImageSourceGetType(source),
              let cgImage = CGImageSourceCreateImageAtIndex(source, 0, nil),
              let dest = CGImageDestinationCreateWithURL(destinationURL as CFURL, type, 1, nil) else {
            throw SafeShareError.unreadableImage
        }

        var cleanProps: [CFString: Any] = [
            kCGImageDestinationLossyCompressionQuality: 0.92,
        ]
        // Keep top-level orientation so portrait photos don't rotate sideways after EXIF strip.
        if let srcProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let orientation = srcProps[kCGImagePropertyOrientation] {
            cleanProps[kCGImagePropertyOrientation] = orientation
        }

        // Re-encoding from the decoded CGImage (rather than copying from source) guarantees XMP, PNG tEXt/iTXt/eXIf,
        // MakerNotes, and embedded thumbnails are completely stripped while preserving the image's color space.
        CGImageDestinationAddImage(dest, cgImage, cleanProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw SafeShareError.writeFailed
        }
    }
}
