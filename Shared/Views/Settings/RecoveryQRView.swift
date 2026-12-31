import SwiftUI
import CoreImage
import CoreImage.CIFilterBuiltins
import Vision
import PDFKit
import UniformTypeIdentifiers
import LelvoCore
#if os(iOS)
import AVFoundation
import PhotosUI
import UIKit
#elseif os(macOS)
import AppKit
#endif

/// Generates crisp, Lelvo-themed QR code images using built-in CoreImage at Error Correction Level H (30% recovery),
/// with deep high-contrast violet modules, rounded finder eyes, and a centered Lelvo mark badge (zero dependencies).
enum RecoveryQRImage {
    /// Generates a high-contrast Lelvo-themed QR CGImage (Level H) with centered Lelvo logo badge and quiet zone.
    static func cgImage(for payload: String, scale: Int = 12) -> CGImage? {
        guard let data = payload.data(using: .utf8) else { return nil }
        let filter = CIFilter.qrCodeGenerator()
        filter.message = data
        filter.correctionLevel = "H"
        guard let output = filter.outputImage else { return nil }

        let ciContext = CIContext(options: [.useSoftwareRenderer: false])
        guard let raw = ciContext.createCGImage(output, from: output.extent) else { return nil }

        let rawW = raw.width
        let rawH = raw.height
        guard rawW > 0, rawW == rawH else { return nil }

        // Read the 1px-per-module bitmap and strip CoreImage's built-in 1-module quiet zone so (0, 0) is guaranteed
        // to be the exact top-left corner of the top-left finder eye.
        var rawBytes = [UInt8](repeating: 255, count: rawW * rawH)
        guard let probe = CGContext(
            data: &rawBytes,
            width: rawW,
            height: rawH,
            bitsPerComponent: 8,
            bytesPerRow: rawW,
            space: CGColorSpaceCreateDeviceGray(),
            bitmapInfo: CGImageAlphaInfo.none.rawValue
        ) else { return nil }
        probe.interpolationQuality = .none
        probe.draw(raw, in: CGRect(x: 0, y: 0, width: rawW, height: rawH))

        var minX = rawW, maxX = -1, minY = rawH, maxY = -1
        for y in 0..<rawH {
            for x in 0..<rawW where rawBytes[y * rawW + x] < 128 {
                if x < minX { minX = x }
                if x > maxX { maxX = x }
                if y < minY { minY = y }
                if y > maxY { maxY = y }
            }
        }
        guard maxX > minX, maxY > minY else { return nil }
        let n = max(maxX - minX + 1, maxY - minY + 1)
        let isDark: (Int, Int) -> Bool = { x, y in
            let rx = x + minX
            let ry = y + minY
            guard rx >= 0, rx < rawW, ry >= 0, ry < rawH else { return false }
            return rawBytes[ry * rawW + rx] < 128
        }

        let quiet = 3
        let cell = CGFloat(scale)
        let total = Int(CGFloat(n + quiet * 2) * cell)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: total,
            height: total,
            bitsPerComponent: 8,
            bytesPerRow: total * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }

        // Flip to top-left origin so drawing matches the module matrix and SwiftUI's LelvoMark path.
        ctx.translateBy(x: 0, y: CGFloat(total))
        ctx.scaleBy(x: 1, y: -1)
        ctx.setAllowsAntialiasing(true)
        ctx.setShouldAntialias(true)

        // Pure white background + quiet zone.
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: total, height: total))

        // High-contrast deep Lelvo indigo (#24066E, >14:1 contrast on white) + brand violet (#4E01F1) accents.
        let deepViolet = CGColor(red: 36 / 255, green: 6 / 255, blue: 110 / 255, alpha: 1)
        let brandViolet = CGColor(red: 78 / 255, green: 1 / 255, blue: 241 / 255, alpha: 1)

        let isFinderZone: (Int, Int) -> Bool = { x, y in
            (x < 7 && y < 7) || (x >= n - 7 && y < 7) || (x < 7 && y >= n - 7)
        }

        // Center knockout zone for the Lelvo logo badge (~18% width -> <3.5% area, well within Level H's 30% margin).
        let centerModules = max(5, Int(round(Double(n) * 0.18))) | 1 // odd count for exact centering
        let badgeStart = (n - centerModules) / 2
        let badgeEnd = badgeStart + centerModules // exclusive

        // 1. Draw rounded data modules outside the 3 finder eyes and center badge.
        ctx.setFillColor(deepViolet)
        let dotInset = cell * 0.05
        let dotSize = cell - dotInset * 2
        let dotRadius = dotSize * 0.28
        for y in 0..<n {
            for x in 0..<n {
                guard isDark(x, y), !isFinderZone(x, y) else { continue }
                if x >= badgeStart && x < badgeEnd && y >= badgeStart && y < badgeEnd { continue }
                let rect = CGRect(
                    x: CGFloat(x + quiet) * cell + dotInset,
                    y: CGFloat(y + quiet) * cell + dotInset,
                    width: dotSize,
                    height: dotSize
                )
                ctx.addPath(CGPath(roundedRect: rect, cornerWidth: dotRadius, cornerHeight: dotRadius, transform: nil))
            }
        }
        ctx.fillPath()

        // 2. Draw crisp rounded Lelvo finder eyes (deep violet outer ring, vibrant brand violet 3x3 core).
        func drawFinder(ox: Int, oy: Int) {
            let x0 = CGFloat(ox + quiet) * cell
            let y0 = CGFloat(oy + quiet) * cell
            let outer = CGRect(x: x0, y: y0, width: 7 * cell, height: 7 * cell)
            let middle = outer.insetBy(dx: cell, dy: cell)
            let inner = outer.insetBy(dx: 2 * cell, dy: 2 * cell)

            ctx.setFillColor(deepViolet)
            ctx.addPath(CGPath(roundedRect: outer, cornerWidth: cell * 1.7, cornerHeight: cell * 1.7, transform: nil))
            ctx.fillPath()

            ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
            ctx.addPath(CGPath(roundedRect: middle, cornerWidth: cell * 1.1, cornerHeight: cell * 1.1, transform: nil))
            ctx.fillPath()

            ctx.setFillColor(brandViolet)
            ctx.addPath(CGPath(roundedRect: inner, cornerWidth: cell * 0.85, cornerHeight: cell * 0.85, transform: nil))
            ctx.fillPath()
        }
        drawFinder(ox: 0, oy: 0)
        drawFinder(ox: n - 7, oy: 0)
        drawFinder(ox: 0, oy: n - 7)

        // 3. Draw centered Lelvo camel-cloud emblem inside a clean white knockout squircle.
        let badgeBox = CGRect(
            x: CGFloat(badgeStart + quiet) * cell,
            y: CGFloat(badgeStart + quiet) * cell,
            width: CGFloat(centerModules) * cell,
            height: CGFloat(centerModules) * cell
        )
        let pad = cell * 0.45
        let pill = badgeBox.insetBy(dx: pad, dy: pad)
        let pillRadius = pill.width * 0.27

        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.addPath(CGPath(roundedRect: badgeBox, cornerWidth: badgeBox.width * 0.28, cornerHeight: badgeBox.width * 0.28, transform: nil))
        ctx.fillPath()

        ctx.setFillColor(brandViolet)
        ctx.addPath(CGPath(roundedRect: pill, cornerWidth: pillRadius, cornerHeight: pillRadius, transform: nil))
        ctx.fillPath()

        // Draw our exact vector LelvoMark centered inside the violet pill.
        let markW = pill.width * 0.72
        let markH = markW / LelvoMark.aspectRatio
        let markRect = CGRect(
            x: pill.midX - markW / 2,
            y: pill.midY - markH / 2,
            width: markW,
            height: markH
        )
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.addPath(LelvoMark().path(in: markRect).cgPath)
        ctx.fillPath()

        return ctx.makeImage()
    }
}

/// Decodes a Lelvo recovery QR code from an image or a Recovery Sheet PDF off the main thread using Vision.
enum RecoveryQRDecoder {
    enum DecodeError: LocalizedError {
        case unreadableFile
        case noQRFound
        case notLelvoQR

        var errorDescription: String? {
            switch self {
            case .unreadableFile: "Couldn't open that file. Choose a Lelvo Recovery Sheet PDF or a clear screenshot of the QR code."
            case .noQRFound: "No QR code found in that file. Make sure the QR code is clear and not cropped."
            case .notLelvoQR: "That QR code isn't a Lelvo recovery key."
            }
        }
    }

    static func decode(fileURL: URL) async throws -> RecoveryKey.QRPayload {
        try await Task.detached(priority: .userInitiated) {
            let accessed = fileURL.startAccessingSecurityScopedResource()
            defer { if accessed { fileURL.stopAccessingSecurityScopedResource() } }

            let cgImage: CGImage?
            if fileURL.pathExtension.lowercased() == "pdf" {
                cgImage = renderPDFPage(url: fileURL)
            } else {
                let data = try Data(contentsOf: fileURL)
                cgImage = imageFromData(data)
            }
            guard let cgImage else { throw DecodeError.unreadableFile }
            return try decode(cgImage: cgImage)
        }.value
    }

    static func decode(imageData: Data) async throws -> RecoveryKey.QRPayload {
        try await Task.detached(priority: .userInitiated) {
            guard let cgImage = imageFromData(imageData) else { throw DecodeError.unreadableFile }
            return try decode(cgImage: cgImage)
        }.value
    }

    private static func decode(cgImage: CGImage) throws -> RecoveryKey.QRPayload {
        let request = VNDetectBarcodesRequest()
        request.symbologies = [.qr]
        let handler = VNImageRequestHandler(cgImage: cgImage, options: [:])
        try handler.perform([request])
        let payloads = (request.results ?? []).compactMap(\.payloadStringValue)
        guard !payloads.isEmpty else { throw DecodeError.noQRFound }
        for raw in payloads {
            if let parsed = RecoveryKey.parseQR(raw) {
                return parsed
            }
        }
        throw DecodeError.notLelvoQR
    }

    private static func renderPDFPage(url: URL) -> CGImage? {
        guard let doc = PDFDocument(url: url), let page = doc.page(at: 0) else { return nil }
        let bounds = page.bounds(for: .mediaBox)
        let scale: CGFloat = 2.0
        let width = max(1, Int(bounds.width * scale))
        let height = max(1, Int(bounds.height * scale))
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        guard let ctx = CGContext(
            data: nil,
            width: width,
            height: height,
            bitsPerComponent: 8,
            bytesPerRow: width * 4,
            space: colorSpace,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        ctx.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
        ctx.scaleBy(x: scale, y: scale)
        page.draw(with: .mediaBox, to: ctx)
        return ctx.makeImage()
    }

    private static func imageFromData(_ data: Data) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }
}

/// Shows a scannable QR code for the active library's recovery key so another iPhone, Mac, or Android phone can
/// unlock in one second without typing 52 characters. Always gated behind Face ID / Touch ID before presenting.
struct LinkDeviceQRSheet: View {
    let payload: String
    let libraryTitle: String
    let shortId: String?
    let providerName: String
    var providerKind: StorageKind? = AppEnvironment.shared.library.location?.kind
    @Environment(\.dismiss) private var dismiss
    @Environment(\.scenePhase) private var scenePhase
    @State private var qrImage: CGImage?

    init(payload: String, libraryTitle: String, shortId: String?, providerName: String, providerKind: StorageKind? = AppEnvironment.shared.library.location?.kind) {
        self.payload = payload
        self.libraryTitle = libraryTitle
        self.shortId = shortId
        self.providerName = providerName
        self.providerKind = providerKind
    }

    init(key: RecoveryKey, libraryTitle: String, shortId: String?, providerName: String, providerKind: StorageKind? = AppEnvironment.shared.library.location?.kind) {
        self.init(payload: key.qrPayload(shortId: shortId), libraryTitle: libraryTitle, shortId: shortId, providerName: providerName, providerKind: providerKind)
    }

    private var libraryLabel: String {
        if let shortId, !shortId.isEmpty { return "\(libraryTitle) · #\(shortId)" }
        return libraryTitle
    }

    private var appleOnlyProvider: Bool {
        providerKind == .dropbox || providerKind == .onedrive
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 20) {
                    VStack(spacing: 6) {
                        Text(libraryLabel)
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 5)
                            .background(Color.cardBackground, in: Capsule())
                            .overlay(Capsule().strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75))

                        Text("Scan on your other device")
                            .font(.title3.weight(.bold))
                            .padding(.top, 2)

                        VStack(alignment: .leading, spacing: 4) {
                            Text("1. Sign in to the same \(providerName) account on your other \(appleOnlyProvider ? "iPhone or Mac" : "iPhone, Mac, or Android phone").")
                            Text("2. Tap “Scan recovery QR” on Welcome back or Unlock.")
                        }
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 4)

                        if appleOnlyProvider {
                            Text("\(providerName) libraries currently work across iPhone and Mac.")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(.top, 2)
                        }
                    }
                    .padding(.top, 6)

                    ZStack {
                        RoundedRectangle(cornerRadius: 20, style: .continuous)
                            .fill(Color.white)
                            .frame(width: 248, height: 248)
                            .shadow(color: .black.opacity(0.08), radius: 14, y: 4)
                            .overlay(
                                RoundedRectangle(cornerRadius: 20, style: .continuous)
                                    .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
                            )

                        if let qrImage {
                            Image(decorative: qrImage, scale: 1.0)
                                .resizable()
                                .scaledToFit()
                                .frame(width: 232, height: 232)
                                .blur(radius: scenePhase == .active ? 0 : 18)
                                .accessibilityLabel("Recovery key QR code for \(libraryLabel)")
                        } else {
                            ProgressView()
                        }
                    }

                    HStack(spacing: 8) {
                        Image(systemName: "eye.slash")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.secondary)
                        Text("Only scan this with your own device. Anyone who scans it with your \(providerName) account can unlock your library.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .padding(.horizontal, 14)
                    .padding(.vertical, 12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                    .overlay(
                        RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                            .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
                    )
                }
                .padding(20)
                .frame(maxWidth: 440)
                .frame(maxWidth: .infinity)
            }
            #if os(iOS)
            .presentationBackground(Color.screenBackground)
            #endif
            .navigationTitle("Link another device")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Done") { dismiss() }
                }
            }
        }
        .task {
            let qrText = payload
            qrImage = await Task.detached(priority: .userInitiated) {
                RecoveryQRImage.cgImage(for: qrText, scale: 10)
            }.value
        }
        .onChange(of: scenePhase) { _, phase in
            // Auto-close when switching away so the key isn't left open in the app switcher.
            if phase == .background { dismiss() }
        }
        #if os(macOS)
        .macSheetSize(width: 440, height: 520)
        #endif
    }
}

/// Scans a Lelvo recovery QR code from camera (iOS) or from a saved Recovery Sheet PDF / screenshot (iOS & macOS).
struct ScanRecoveryQRSheet: View {
    var expectedShortId: String? = nil
    /// All known library short IDs in this account: if a user scans a QR for a sibling library in the same account,
    /// we accept it so the caller can auto-switch and unlock in one step instead of making them go back and scan twice.
    var allowedShortIds: Set<String> = []
    var providerName: String? = nil
    let onScanned: (RecoveryKey.QRPayload) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var error: String?
    @State private var showingFileImporter = false
    @State private var decodingFile = false
    @State private var handled = false
    #if os(iOS)
    @State private var cameraPermission: AVAuthorizationStatus = AVCaptureDevice.authorizationStatus(for: .video)
    @State private var pickedPhoto: PhotosPickerItem?
    #endif

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                #if os(iOS)
                cameraSection
                #else
                macImportSection
                #endif

                if let error {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Image(systemName: "exclamationmark.triangle.fill")
                            .foregroundStyle(DS.ColorToken.destructive)
                        Text(error)
                            .font(.footnote)
                            .foregroundStyle(DS.ColorToken.destructive)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(DS.ColorToken.destructive.opacity(0.10), in: RoundedRectangle(cornerRadius: DS.Radius.md, style: .continuous))
                    .padding(.horizontal, 20)
                }

                #if os(iOS)
                HStack(spacing: 12) {
                    Button {
                        showingFileImporter = true
                    } label: {
                        Label("From PDF / Files", systemImage: "doc.richtext")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                                    .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(decodingFile)

                    PhotosPicker(selection: $pickedPhoto, matching: .images) {
                        Label("From Photos", systemImage: "photo")
                            .font(.subheadline.weight(.medium))
                            .frame(maxWidth: .infinity)
                            .padding(.vertical, 12)
                            .background(Color.cardBackground, in: RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous))
                            .overlay(
                                RoundedRectangle(cornerRadius: DS.Radius.lg, style: .continuous)
                                    .strokeBorder(DS.ColorToken.hairline, lineWidth: 0.75)
                            )
                    }
                    .buttonStyle(.plain)
                    .disabled(decodingFile)
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 16)
                #endif
            }
            #if os(iOS)
            .presentationBackground(Color.screenBackground)
            #endif
            .navigationTitle("Scan recovery QR")
            .inlineNavigationTitle()
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
            .fileImporter(
                isPresented: $showingFileImporter,
                allowedContentTypes: [.pdf, .image],
                allowsMultipleSelection: false
            ) { result in
                handleFileSelection(result)
            }
            #if os(iOS)
            .onChange(of: pickedPhoto) { _, item in
                guard let item else { return }
                pickedPhoto = nil
                decodePhotoItem(item)
            }
            .task {
                if cameraPermission == .notDetermined {
                    let granted = await AVCaptureDevice.requestAccess(for: .video)
                    cameraPermission = granted ? .authorized : .denied
                }
            }
            #endif
        }
        #if os(macOS)
        .macSheetSize(width: 440, height: 380)
        #endif
    }

    #if os(iOS)
    @ViewBuilder
    private var cameraSection: some View {
        switch cameraPermission {
        case .authorized:
            ZStack {
                QRCameraPreview { raw in
                    handleRawScan(raw)
                }
                .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(Color.white.opacity(0.22), lineWidth: 1)
                )

                // Clean Apple-style viewfinder square.
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(Color.white.opacity(0.9), lineWidth: 2.5)
                    .frame(width: 210, height: 210)
                    .shadow(color: .black.opacity(0.35), radius: 8)

                VStack {
                    Spacer()
                    Text("Point at the QR code on your other device or recovery sheet")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.white)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(.black.opacity(0.60), in: Capsule())
                        .padding(.bottom, 16)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .padding(.horizontal, 20)
            .padding(.top, 8)

        case .notDetermined:
            VStack(spacing: 12) {
                ProgressView()
                Text("Waiting for camera permission…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)

        default:
            VStack(spacing: 14) {
                Image(systemName: "camera.fill")
                    .font(.system(size: 36))
                    .foregroundStyle(.secondary)
                Text("Camera access is off")
                    .font(.headline)
                Text("Allow camera access in Settings to scan a QR code from another device, or import your Recovery Sheet PDF below.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 24)
                Button("Open Settings") {
                    if let url = URL(string: UIApplication.openSettingsURLString) {
                        UIApplication.shared.open(url)
                    }
                }
                .font(.subheadline.weight(.semibold))
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    #else
    private var macImportSection: some View {
        VStack(spacing: 16) {
            Spacer(minLength: 8)
            Image(systemName: "qrcode.viewfinder")
                .font(.system(size: 46, weight: .regular))
                .foregroundStyle(DS.ColorToken.brand)
            Text("Scan a Recovery Sheet PDF or QR screenshot")
                .font(.headline)
            Text("Choose your saved Lelvo Recovery Sheet PDF, or a screenshot of the QR code from your iPhone or Android phone.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 24)
            PrimaryCapsuleButton(title: "Choose PDF or image…", enabled: !decodingFile, busy: decodingFile, busyTitle: "Reading QR code…") {
                showingFileImporter = true
            }
            .frame(maxWidth: 260)
            Spacer(minLength: 8)
        }
        .padding(.horizontal, 20)
    }
    #endif

    private func handleRawScan(_ raw: String) {
        guard !handled else { return }
        guard let payload = RecoveryKey.parseQR(raw) else {
            if error != "That QR code isn't a Lelvo recovery key." {
                Haptics.error()
                error = "That QR code isn't a Lelvo recovery key."
            }
            return
        }
        accept(payload)
    }

    private func accept(_ payload: RecoveryKey.QRPayload) {
        guard !handled else { return }
        if let scannedId = payload.shortId?.lowercased(), !scannedId.isEmpty {
            let allowed = Set(allowedShortIds.map { $0.lowercased() })
            if !allowed.isEmpty {
                if !allowed.contains(scannedId) {
                    let place = providerName.map { "this \($0) account" } ?? "this account"
                    let msg = "No library #\(scannedId) was found in \(place). Make sure you signed into the same account as your other device."
                    if error != msg {
                        Haptics.error()
                        error = msg
                    }
                    return
                }
            } else if !payload.matchesLibrary(shortId: expectedShortId), let expectedShortId {
                let msg = "This QR code is for library #\(scannedId), not #\(expectedShortId)."
                if error != msg {
                    Haptics.error()
                    error = msg
                }
                return
            }
        }
        handled = true
        error = nil
        Haptics.success()
        dismiss()
        onScanned(payload)
    }

    private func handleFileSelection(_ result: Result<[URL], Error>) {
        switch result {
        case .failure:
            return
        case .success(let urls):
            guard let url = urls.first else { return }
            decodingFile = true
            error = nil
            Task {
                defer { decodingFile = false }
                do {
                    let payload = try await RecoveryQRDecoder.decode(fileURL: url)
                    accept(payload)
                } catch {
                    Haptics.error()
                    self.error = error.localizedDescription
                }
            }
        }
    }

    #if os(iOS)
    private func decodePhotoItem(_ item: PhotosPickerItem) {
        decodingFile = true
        error = nil
        Task {
            defer { decodingFile = false }
            do {
                guard let data = try await item.loadTransferable(type: Data.self) else {
                    throw RecoveryQRDecoder.DecodeError.unreadableFile
                }
                let payload = try await RecoveryQRDecoder.decode(imageData: data)
                accept(payload)
            } catch {
                Haptics.error()
                self.error = error.localizedDescription
            }
        }
    }
    #endif
}

#if os(iOS)
/// Live AVFoundation QR scanner. Runs session setup and start/stop on a dedicated background queue so the main thread
/// never stalls while the camera opens or closes.
private struct QRCameraPreview: UIViewControllerRepresentable {
    let onCode: (String) -> Void

    func makeUIViewController(context: Context) -> QRCameraViewController {
        let vc = QRCameraViewController()
        vc.onCode = onCode
        return vc
    }

    func updateUIViewController(_ uiViewController: QRCameraViewController, context: Context) {
        uiViewController.onCode = onCode
    }
}

private final class QRCameraViewController: UIViewController, AVCaptureMetadataOutputObjectsDelegate {
    var onCode: ((String) -> Void)?
    private let session = AVCaptureSession()
    private let sessionQueue = DispatchQueue(label: "app.lelvo.qr.camera")
    private var previewLayer: AVCaptureVideoPreviewLayer?
    private var configured = false

    override func viewDidLoad() {
        super.viewDidLoad()
        view.backgroundColor = .black
        let layer = AVCaptureVideoPreviewLayer(session: session)
        layer.videoGravity = .resizeAspectFill
        layer.frame = view.bounds
        view.layer.addSublayer(layer)
        previewLayer = layer

        sessionQueue.async { [weak self] in
            self?.configureAndStart()
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        previewLayer?.frame = view.bounds
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        sessionQueue.async { [weak self] in
            guard let self, self.configured, !self.session.isRunning else { return }
            self.session.startRunning()
        }
    }

    override func viewWillDisappear(_ animated: Bool) {
        super.viewWillDisappear(animated)
        sessionQueue.async { [weak self] in
            guard let self, self.session.isRunning else { return }
            self.session.stopRunning()
        }
    }

    private func configureAndStart() {
        guard !configured else {
            if !session.isRunning { session.startRunning() }
            return
        }
        session.beginConfiguration()
        guard let device = AVCaptureDevice.default(for: .video),
              let input = try? AVCaptureDeviceInput(device: device),
              session.canAddInput(input) else {
            session.commitConfiguration()
            return
        }
        session.addInput(input)

        let output = AVCaptureMetadataOutput()
        guard session.canAddOutput(output) else {
            session.commitConfiguration()
            return
        }
        session.addOutput(output)
        output.setMetadataObjectsDelegate(self, queue: DispatchQueue.main)
        if output.availableMetadataObjectTypes.contains(.qr) {
            output.metadataObjectTypes = [.qr]
        }
        // Commit before startRunning() — AVFoundation throws NSGenericException if startRunning() is called mid-transaction.
        session.commitConfiguration()
        configured = true
        session.startRunning()
    }

    func metadataOutput(_ output: AVCaptureMetadataOutput, didOutput metadataObjects: [AVMetadataObject], from connection: AVCaptureConnection) {
        guard let obj = metadataObjects.first as? AVMetadataMachineReadableCodeObject,
              obj.type == .qr,
              let value = obj.stringValue else { return }
        onCode?(value)
    }
}
#endif
