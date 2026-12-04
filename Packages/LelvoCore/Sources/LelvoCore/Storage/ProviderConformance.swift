import Foundation

/// Plays `docs/test-vectors/provider-conformance.json` against a provider (D-003). The unit tests run it on the fakes;
/// Debug builds run it on a real provider (task 3.4: "conformance suite passes against real Drive"). Android plays the
/// same file. Results name steps only: never a ref, token or byte of content.
public enum ProviderConformance {
    public struct Vectors: Decodable, Sendable {
        public let v: Int
        public let scenarios: [Scenario]
    }
    public struct Scenario: Decodable, Sendable {
        public let name: String
        public let fakeOnly: Bool?
        public let steps: [Step]
    }
    public struct Step: Decodable, Sendable {
        public let op: String
        public let `as`: String?, ref: String?, refs: [String]?, hex: String?, expectHex: String?, expectError: String?
        public let bytes: Int64?, from: Int64?, to: Int64?, pageSize: Int?, expectSize: Int64?
        public let expect: Expect?
    }
    public enum Expect: Decodable, Sendable {
        case bool(Bool), names([String])
        public init(from decoder: Decoder) throws {
            let c = try decoder.singleValueContainer()
            if let b = try? c.decode(Bool.self) { self = .bool(b) } else { self = .names(try c.decode([String].self)) }
        }
    }

    public static func decode(_ data: Data) throws -> Vectors { try JSONDecoder().decode(Vectors.self, from: data) }

    public static func errorName(_ e: StorageError) -> String {
        switch e {
        case .authExpired: "authExpired"
        case .authRevoked: "authRevoked"
        case .quotaExceeded: "quotaExceeded"
        case .rateLimited: "rateLimited"
        case .networkUnavailable: "networkUnavailable"
        case .transientServerError: "transientServerError"
        case .integrityMismatch: "integrityMismatch"
        case .notFound: "notFound"
        case .cancelled: "cancelled"
        case .refused: "refused"
        case .noLibrary: "noLibrary"
        case .libraryUnavailable: "libraryUnavailable"
        }
    }

    /// Plays one scenario and returns what didn't match (empty: passed). Objects it made are deleted at the end, so a
    /// run against a real library leaves nothing behind. Throws only when a call fails that the scenario didn't expect.
    public static func play(_ scenario: Scenario, on p: any StorageProvider, scratch: URL,
                            truncateNextPut: (Int64) async -> Void) async throws -> [String] {
        var failures: [String] = []
        var refs: [String: ObjectRef] = [:]
        var sent: [String: (OutgoingObject, StoredObject)] = [:]
        func names(_ found: [ObjectRef]) -> [String] { found.compactMap { r in refs.first { $0.value == r }?.key } }
        func fail(_ step: Step, _ what: String) { failures.append("\(scenario.name) / \(step.op): \(what)") }
        defer {
            let made = Array(refs.values)
            if !made.isEmpty { Task { try? await p.delete(made) } }
        }
        for step in scenario.steps {
            switch step.op {
            case "truncateNextPut":
                await truncateNextPut(step.bytes ?? 0)
            case "put":
                let data = bytes(step.hex ?? "")
                let file = scratch.appendingPathComponent("conf-\(UUID().uuidString).bin")
                try data.write(to: file)
                defer { try? FileManager.default.removeItem(at: file) }
                let out = OutgoingObject(name: KeptPart.opaqueName(), file: file, size: Int64(data.count),
                                         meta: .caption("CG1E:test"), sha256: IndexCodec.sha256Hex(data))
                let stored = try await p.put(out) { _ in }
                refs[step.as ?? ""] = stored.ref
                sent[step.as ?? ""] = (out, stored)
            case "confirm":
                guard let (out, stored) = sent[step.ref ?? ""], case .bool(let want)? = step.expect else { fail(step, "bad step"); continue }
                if StorageConfirmation.confirms(stored, sent: out, requireChecksum: p.limits.requiresChecksum) != want {
                    fail(step, "expected \(want)")
                }
            case "listAll":
                // Only the refs this scenario made: a real library may hold other objects.
                var all: [ObjectRef] = []
                var cursor: ListCursor?
                repeat {
                    let page = try await p.list(after: cursor, pageSize: step.pageSize ?? 100)
                    all += page.objects.map(\.ref)
                    cursor = page.next
                } while cursor != nil
                guard case .names(let want)? = step.expect else { fail(step, "bad step"); continue }
                if names(all) != want { fail(step, "listed \(names(all)), expected \(want)") }
            case "read":
                guard let ref = refs[step.ref ?? ""], let from = step.from, let to = step.to else { fail(step, "bad step"); continue }
                do {
                    let got = try await p.read(ref, range: from..<to, priority: 32)
                    if step.expectError != nil { fail(step, "expected \(step.expectError!)") }
                    if hex(got) != step.expectHex { fail(step, "wrong bytes") }
                } catch let e as StorageError {
                    if errorName(e) != step.expectError { fail(step, "got \(errorName(e))") }
                }
            case "delete":
                try await p.delete((step.refs ?? []).compactMap { refs[$0] })
            case "describe":
                guard let ref = refs[step.ref ?? ""] else { fail(step, "bad step"); continue }
                let info = try await p.describe(ref)
                if info?.size != step.expectSize { fail(step, "size \(String(describing: info?.size))") }
            case "exists":
                let found = try await p.exists((step.refs ?? []).compactMap { refs[$0] })
                guard case .names(let want)? = step.expect else { fail(step, "bad step"); continue }
                if Set(names(Array(found))) != Set(want) { fail(step, "found \(names(Array(found)))") }
            default:
                fail(step, "unknown op")
            }
        }
        return failures
    }

    static func bytes(_ hex: String) -> Data {
        Data(stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(hex.dropFirst($0).prefix(2), radix: 16) })
    }

    static func hex(_ d: Data) -> String { d.map { String(format: "%02x", $0) }.joined() }
}
