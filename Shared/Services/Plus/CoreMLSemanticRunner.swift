import CoreGraphics
import CoreML
import CoreVideo
import Foundation
import LelvoCore

/// Native Apple CoreML runner for dual-encoder CLIP / MobileCLIP2 models on Apple Neural Engine (`computeUnits = .all`).
/// Swappable to any future CoreML `.mlpackage` / `.mlmodelc` image+text encoder pair without changing storage or search code.
final class CoreMLSemanticRunner: SemanticEmbeddingRunner, @unchecked Sendable {
    let modelId: String
    let dimensions: Int

    private let imageModel: MLModel
    private let textModel: MLModel
    private let imageInputName: String
    private let imageOutputName: String
    private let textInputName: String
    private let textOutputName: String
    private let imageSize: Int
    private let contextLength: Int
    /// Optional CLIP BPE vocabulary (`token -> id`) loaded from a model bundle's `vocab.json` for real MobileCLIP2 accuracy.
    private let vocabulary: [String: Int32]

    enum RunnerError: LocalizedError {
        case invalidModelLayout
        case pixelBufferCreationFailed
        case unexpectedOutput

        var errorDescription: String? {
            switch self {
            case .invalidModelLayout: return "The search model couldn't be opened. Try downloading it again."
            case .pixelBufferCreationFailed: return "Couldn't prepare this photo for on-device search."
            case .unexpectedOutput: return "Couldn't read the search model output. Try downloading it again."
            }
        }
    }

    /// Loads a compiled (`.mlmodelc`) or raw (`.mlpackage`) image+text CoreML model pair, plus optional CLIP BPE `vocab.json`.
    init(
        modelId: String,
        dimensions: Int = SemanticVector.defaultDimensions,
        imageModelURL: URL,
        textModelURL: URL,
        vocabularyURL: URL? = nil,
        imageSize: Int = 256,
        contextLength: Int = 77
    ) throws {
        self.modelId = modelId
        self.dimensions = dimensions
        self.imageSize = imageSize
        self.contextLength = contextLength
        if let vocabularyURL,
           let data = try? Data(contentsOf: vocabularyURL),
           let parsed = try? JSONDecoder().decode([String: Int32].self, from: data) {
            self.vocabulary = parsed
        } else {
            self.vocabulary = [:]
        }

        let config = MLModelConfiguration()
        config.computeUnits = .all

        let compiledImageURL = try Self.ensureCompiled(imageModelURL)
        let compiledTextURL = try Self.ensureCompiled(textModelURL)
        self.imageModel = try MLModel(contentsOf: compiledImageURL, configuration: config)
        self.textModel = try MLModel(contentsOf: compiledTextURL, configuration: config)

        guard let imgIn = imageModel.modelDescription.inputDescriptionsByName.keys.first,
              let imgOut = imageModel.modelDescription.outputDescriptionsByName.keys.first,
              let txtIn = textModel.modelDescription.inputDescriptionsByName.keys.first,
              let txtOut = textModel.modelDescription.outputDescriptionsByName.keys.first else {
            throw RunnerError.invalidModelLayout
        }
        self.imageInputName = imgIn
        self.imageOutputName = imgOut
        self.textInputName = txtIn
        self.textOutputName = txtOut
    }

    func encodeImage(_ image: PlatformImage) async throws -> [Float] {
        guard let cg = Self.cgImage(from: image) else { throw RunnerError.pixelBufferCreationFailed }
        let buffer = try Self.makePixelBuffer(from: cg, size: imageSize)
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            imageInputName: MLFeatureValue(pixelBuffer: buffer)
        ])
        let output = try await imageModel.prediction(from: provider)
        guard let array = output.featureValue(for: imageOutputName)?.multiArrayValue else {
            throw RunnerError.unexpectedOutput
        }
        return SemanticVector.normalize(Self.extractFloats(from: array))
    }

    func encodeText(_ query: String) async throws -> [Float] {
        let tokens = tokenize(query, contextLength: contextLength)
        let input = try MLMultiArray(shape: [1, NSNumber(value: contextLength)], dataType: .int32)
        for i in 0..<contextLength {
            input[i] = NSNumber(value: tokens[i])
        }
        let provider = try MLDictionaryFeatureProvider(dictionary: [
            textInputName: MLFeatureValue(multiArray: input)
        ])
        let output = try await textModel.prediction(from: provider)
        guard let array = output.featureValue(for: textOutputName)?.multiArrayValue else {
            throw RunnerError.unexpectedOutput
        }
        return SemanticVector.normalize(Self.extractFloats(from: array))
    }

    // MARK: - Helpers

    private static func ensureCompiled(_ url: URL) throws -> URL {
        if url.pathExtension == "mlmodelc" { return url }
        // Cache the compiled `.mlmodelc` alongside the model bundle so subsequent launches don't recompile
        // ~50 MB into `/tmp` on every start.
        let cached = url.deletingPathExtension().appendingPathExtension("mlmodelc")
        if FileManager.default.fileExists(atPath: cached.path) {
            return cached
        }
        let tempCompiled = try MLModel.compileModel(at: url)
        do {
            try FileManager.default.moveItem(at: tempCompiled, to: cached)
            return cached
        } catch {
            // If another thread/run already placed the compiled bundle, reuse it and clean up the duplicate temp folder.
            if FileManager.default.fileExists(atPath: cached.path) {
                try? FileManager.default.removeItem(at: tempCompiled)
                return cached
            }
            return tempCompiled
        }
    }

    private static func cgImage(from image: PlatformImage) -> CGImage? {
        #if os(iOS)
        return image.cgImage
        #else
        var rect = CGRect(origin: .zero, size: image.size)
        return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        #endif
    }

    private static func makePixelBuffer(from cgImage: CGImage, size: Int) throws -> CVPixelBuffer {
        var pixelBuffer: CVPixelBuffer?
        let attrs: [CFString: Any] = [
            kCVPixelBufferCGImageCompatibilityKey: true,
            kCVPixelBufferCGBitmapContextCompatibilityKey: true,
        ]
        let status = CVPixelBufferCreate(
            kCFAllocatorDefault,
            size,
            size,
            kCVPixelFormatType_32BGRA,
            attrs as CFDictionary,
            &pixelBuffer
        )
        guard status == kCVReturnSuccess, let buffer = pixelBuffer else {
            throw RunnerError.pixelBufferCreationFailed
        }
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        guard let base = CVPixelBufferGetBaseAddress(buffer),
              let ctx = CGContext(
                data: base,
                width: size,
                height: size,
                bitsPerComponent: 8,
                bytesPerRow: CVPixelBufferGetBytesPerRow(buffer),
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedFirst.rawValue | CGBitmapInfo.byteOrder32Little.rawValue
              ) else {
            throw RunnerError.pixelBufferCreationFailed
        }
        ctx.interpolationQuality = .medium
        // Center-crop square before scaling so aspect ratios aren't distorted (standard CLIP preprocessing).
        let w = CGFloat(cgImage.width)
        let h = CGFloat(cgImage.height)
        let side = min(w, h)
        let cropRect = CGRect(x: (w - side) / 2, y: (h - side) / 2, width: side, height: side)
        let cropped = cgImage.cropping(to: cropRect) ?? cgImage
        ctx.draw(cropped, in: CGRect(x: 0, y: 0, width: size, height: size))
        return buffer
    }

    private static func extractFloats(from array: MLMultiArray) -> [Float] {
        let count = array.count
        var out = [Float](repeating: 0, count: count)
        switch array.dataType {
        case .float32:
            let ptr = array.dataPointer.bindMemory(to: Float.self, capacity: count)
            for i in 0..<count { out[i] = ptr[i] }
        case .float16:
            let ptr = array.dataPointer.bindMemory(to: UInt16.self, capacity: count)
            for i in 0..<count { out[i] = SemanticVector.halfBitsToFloat(ptr[i]) }
        default:
            for i in 0..<count { out[i] = array[i].floatValue }
        }
        return out
    }

    /// Encodes `text` using the model bundle's CLIP vocabulary (`vocab.json`) when present, with deterministic fallback.
    private func tokenize(_ text: String, contextLength: Int) -> [Int32] {
        var tokens = [Int32](repeating: 0, count: contextLength)
        guard contextLength >= 2 else { return tokens }
        tokens[0] = vocabulary["<|startoftext|>"] ?? 49406
        let words = text.lowercased().split(whereSeparator: { !$0.isLetter && !$0.isNumber })
        var cursor = 1
        for word in words {
            if cursor >= contextLength - 1 { break }
            let w = String(word)
            if let exact = vocabulary["\(w)</w>"] ?? vocabulary[w] {
                tokens[cursor] = exact
                cursor += 1
                continue
            }
            if !vocabulary.isEmpty {
                // Greedy longest-subword split against the CLIP BPE table.
                var remaining = w
                var matchedAny = false
                while !remaining.isEmpty && cursor < contextLength - 1 {
                    var found: (Int32, Int)? = nil
                    for len in stride(from: remaining.count, through: 1, by: -1) {
                        let prefix = String(remaining.prefix(len))
                        let key = (len == remaining.count) ? "\(prefix)</w>" : prefix
                        if let id = vocabulary[key] ?? vocabulary[prefix] {
                            found = (id, len)
                            break
                        }
                    }
                    if let (id, len) = found {
                        tokens[cursor] = id
                        cursor += 1
                        remaining = String(remaining.dropFirst(len))
                        matchedAny = true
                    } else {
                        remaining = String(remaining.dropFirst())
                    }
                }
                if matchedAny { continue }
            }
            var hash: UInt32 = 2166136261
            for b in w.utf8 {
                hash ^= UInt32(b)
                hash = hash &* 16777619
            }
            tokens[cursor] = Int32((hash % 49000) + 256)
            cursor += 1
        }
        tokens[min(cursor, contextLength - 1)] = vocabulary["<|endoftext|>"] ?? 49407
        return tokens
    }
}
