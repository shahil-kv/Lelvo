import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Step 12 (Plus): Safe Share privacy stripper.
/// Creates a temporary copy of an image with GPS coordinates, camera make/model, EXIF, TIFF, and IPTC metadata
/// removed while preserving visual quality and display orientation. Zero external dependencies (`ImageIO`).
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

    /// Writes a metadata-stripped copy of `sourceURL` to `destinationURL`, stripping GPS, EXIF, TIFF, and IPTC tags
    /// while preserving image orientation and color profile.
    static func stripMetadata(from sourceURL: URL, to destinationURL: URL) throws {
        guard let source = CGImageSourceCreateWithURL(sourceURL as CFURL, nil),
              let type = CGImageSourceGetType(source),
              let dest = CGImageDestinationCreateWithURL(destinationURL as CFURL, type, 1, nil) else {
            throw SafeShareError.unreadableImage
        }

        var cleanProps: [CFString: Any] = [
            kCGImagePropertyGPSDictionary: kCFNull as Any,
            kCGImagePropertyExifDictionary: kCFNull as Any,
            kCGImagePropertyExifAuxDictionary: kCFNull as Any,
            kCGImagePropertyTIFFDictionary: kCFNull as Any,
            kCGImagePropertyIPTCDictionary: kCFNull as Any,
            kCGImagePropertyDNGDictionary: kCFNull as Any,
            kCGImagePropertyCIFFDictionary: kCFNull as Any,
            kCGImageProperty8BIMDictionary: kCFNull as Any,
            kCGImagePropertyMakerAppleDictionary: kCFNull as Any,
            kCGImagePropertyMakerCanonDictionary: kCFNull as Any,
            kCGImagePropertyMakerNikonDictionary: kCFNull as Any,
            kCGImagePropertyMakerFujiDictionary: kCFNull as Any,
        ]
        // Keep top-level orientation so portrait photos don't rotate sideways after EXIF strip.
        if let srcProps = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
           let orientation = srcProps[kCGImagePropertyOrientation] {
            cleanProps[kCGImagePropertyOrientation] = orientation
        }

        CGImageDestinationAddImageFromSource(dest, source, 0, cleanProps as CFDictionary)
        guard CGImageDestinationFinalize(dest) else {
            try? FileManager.default.removeItem(at: destinationURL)
            throw SafeShareError.writeFailed
        }
    }
}
