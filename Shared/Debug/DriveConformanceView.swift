#if DEBUG
import SwiftUI
import LelvoCore

/// Debug only, launched with `-driveConformance`: runs the shared provider scenarios and Drive's own checks against
/// real Google Drive (task 3.4 "done when"). Works in its own folder, "Lelvo Conformance", never in a library, and
/// deletes it at the end. The report names steps and results only: no tokens, file ids or content.
@MainActor
final class DriveConformanceModel: ObservableObject {
    @Published var lines: [String] = []
    @Published var busy = false
    @Published var signedIn = GoogleSignIn.isSignedIn

    static let folderName = "Lelvo Conformance"

    private func log(_ s: String) {
        lines.append(s)
        appLog("[Drive check] \(s)")
    }

    func signIn() {
        guard !busy else { return }
        busy = true
        Task {
            defer { busy = false }
            do {
                _ = try await GoogleSignIn.shared.signIn()
                signedIn = true
                log("Signed in")
            } catch {
                log("Sign-in stopped: \(error.localizedDescription)")
            }
        }
    }

    func signOut() {
        GoogleSignIn.forget()
        signedIn = false
        log("Signed out on this device (grant kept)")
    }

    func run() {
        guard !busy else { return }
        busy = true
        lines = []
        Task {
            defer { busy = false }
            do { try await runAll() } catch { log("STOP: \(error.localizedDescription)") }
        }
    }

    private func runAll() async throws {
        guard let tokens = GoogleSignIn.tokenSource() else { throw StorageError.authExpired }
        let client = DriveClient(transport: GoogleSignIn.transport, tokens: tokens)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("drive-check", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: scratch) }

        // Leftovers of an earlier run that stopped half-way.
        for old in try await client.folders(named: Self.folderName) { try await client.delete(old.id) }
        let folder = try await client.createFolder(named: Self.folderName)
        defer { Task { try? await client.delete(folder.id) } }
        let provider = DriveProvider(client: client, folderId: folder.id, sessions: InMemoryDriveUploadSessions(),
                                     hadItems: { false }, forgetSignIn: {})
        let t0 = Date()

        // 1. The shared scenarios (Android plays the same file).
        guard let url = Bundle.main.url(forResource: "provider-conformance", withExtension: "json") else {
            throw StorageError.notFound
        }
        let vectors = try await Task.detached { try ProviderConformance.decode(Data(contentsOf: url)) }.value
        var failed = 0
        for scenario in vectors.scenarios where scenario.fakeOnly != true {
            let failures = try await ProviderConformance.play(scenario, on: provider, scratch: scratch) { _ in }
            failed += failures.count
            log(failures.isEmpty ? "PASS \(scenario.name)" : "FAIL \(scenario.name): \(failures.joined(separator: "; "))")
        }

        // 2. Drive's own: a multi-chunk upload, resumed with a new session object, a ranged read, the checksum rule.
        let size = 2 * DriveClient.chunkSize + 123_457
        let file = scratch.appendingPathComponent("big.bin")
        // Off the main actor: 16 MB to fill, write and hash.
        let (bytes, sha) = try await Task.detached(priority: .userInitiated) { () throws -> (Data, String) in
            var bytes = Data(count: size)
            bytes.withUnsafeMutableBytes { (p: UnsafeMutableRawBufferPointer) in
                for i in 0..<size { p[i] = UInt8(truncatingIfNeeded: i &* 31 &+ 7) }
            }
            try bytes.write(to: file)
            return (bytes, IndexCodec.sha256Hex(bytes))
        }.value
        let out = OutgoingObject(name: KeptPart.opaqueName(), file: file, size: Int64(size), meta: .caption("CG1E:check"), sha256: sha)

        // Stop after the first chunk like a killed app, then resume from the saved session with a fresh provider.
        let sessions = InMemoryDriveUploadSessions()
        let firstChunkOnly = StopAfterPuts(GoogleSignIn.transport, puts: 1)
        let killed = DriveProvider(client: DriveClient(transport: firstChunkOnly, tokens: tokens, maxRetries: 0), folderId: folder.id,
                                   sessions: sessions, hadItems: { false }, forgetSignIn: {})
        do { _ = try await killed.put(out) { _ in }; log("FAIL resume: the first try wasn't stopped") } catch {}
        let resumed = DriveProvider(client: client, folderId: folder.id, sessions: sessions, hadItems: { false }, forgetSignIn: {})
        let first = FirstProgress()
        let stored = try await resumed.put(out) { first.note($0) }
        let resumedFrom = first.value
        let resumeOK = resumedFrom >= Int64(DriveClient.chunkSize)
        check("resumable upload continues from the saved session (from \(resumedFrom / 1_048_576) MiB)", resumeOK, &failed)
        check("size and SHA-256 confirm the upload",
              StorageConfirmation.confirms(stored, sent: out, requireChecksum: true), &failed)
        let range: Range<Int64> = Int64(DriveClient.chunkSize - 100)..<Int64(DriveClient.chunkSize + 100)
        let read = try await provider.read(stored.ref, range: range, priority: 1)
        check("ranged read across a chunk edge", read == bytes.subdata(in: Int(range.lowerBound)..<Int(range.upperBound)), &failed)
        let info = try await provider.describe(stored.ref)
        check("describe reports size and SHA-256", info == ObjectInfo(size: Int64(size), sha256: sha), &failed)
        let account = try await provider.account()
        check("free space known", account.freeBytes != nil, &failed)
        let clock = await provider.serverTime(timeout: 10)
        check("server clock within 5 min of this device", clock.map { abs($0.timeIntervalSinceNow) < 300 } ?? false, &failed)
        let big = "CG1E:" + String(repeating: "A", count: DriveProvider.maxCaptionBytes)
        do {
            _ = try await provider.put(OutgoingObject(name: KeptPart.opaqueName(), file: file, size: Int64(size), meta: .caption(big))) { _ in }
            check("a caption over 16 KB is refused", false, &failed)
        } catch { check("a caption over 16 KB is refused", (error as? StorageError) == .refused, &failed) }
        try await provider.delete([stored.ref])

        log(String(format: "%@ in %.1f s", failed == 0 ? "ALL PASSED" : "\(failed) FAILED", Date().timeIntervalSince(t0)))
    }

    private func check(_ name: String, _ ok: Bool, _ failed: inout Int) {
        if !ok { failed += 1 }
        log("\(ok ? "PASS" : "FAIL") \(name)")
    }
}

/// The first progress value an upload reports: where a resumed upload started.
private final class FirstProgress: @unchecked Sendable {
    private let lock = NSLock()
    private var first: Int64 = -1
    func note(_ v: Int64) { lock.withLock { if first < 0 { first = v } } }
    var value: Int64 { lock.withLock { first } }
}

/// Lets `puts` upload chunks through, then fails like an app that was killed.
private final class StopAfterPuts: DriveTransport, @unchecked Sendable {
    private let inner: DriveTransport
    private var left: Int
    private let lock = NSLock()
    init(_ inner: DriveTransport, puts: Int) { self.inner = inner; left = puts }
    func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
        let isChunk = request.httpMethod == "PUT"
        let stop: Bool = lock.withLock {
            guard isChunk else { return false }
            if left == 0 { return true }
            left -= 1
            return false
        }
        if stop { throw CancellationError() }
        return try await inner.send(request, body: body)
    }
}

struct DriveConformanceView: View {
    @StateObject private var model = DriveConformanceModel()

    var body: some View {
        NavigationStack {
            List {
                Section {
                    if model.signedIn {
                        Button("Run the Drive check", action: model.run).disabled(model.busy)
                        Button("Sign out on this device", role: .destructive, action: model.signOut).disabled(model.busy)
                    } else {
                        Button("Sign in with Google", action: model.signIn).disabled(model.busy || GoogleSignIn.oauth == nil)
                        if GoogleSignIn.oauth == nil { Text("No Google client id in this build.").foregroundStyle(.secondary) }
                    }
                    if model.busy { ProgressView() }
                }
                Section("Results") {
                    ForEach(Array(model.lines.enumerated()), id: \.offset) { _, line in
                        Text(line).font(.callout.monospaced()).textSelection(.enabled)
                    }
                }
            }
            .navigationTitle("Drive check")
        }
    }
}
#endif
