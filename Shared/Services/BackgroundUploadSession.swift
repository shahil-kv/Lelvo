import Foundation
import LelvoCore
import os

/// System background HTTP upload manager (`URLSessionConfiguration.background` / `nsurlsessiond`).
/// Allows encrypted Google Drive and S3 `.cgfe` files to finish uploading even after iOS suspends the app
/// (the same system mechanism Google Photos and Ente Photos use on iOS).
/// Telegram uses TDLib's in-process MTProto socket and relies on `BGProcessingTask` instead.
final class BackgroundUploadSession: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, URLSessionDelegate, @unchecked Sendable {
    static let shared = BackgroundUploadSession()
    static let sessionIdentifier = "app.lelvo.background-upload"

    private let lock = OSAllocatedUnfairLock()
    private var completionHandlers: [String: () -> Void] = [:]
    private var taskContinuations: [Int: CheckedContinuation<(Data, HTTPURLResponse), Error>] = [:]
    private var taskBuffers: [Int: Data] = [:]
    private var taskProgress: [Int: @Sendable (Int64) -> Void] = [:]
    private var earlyCancelledTasks: Set<Int> = []
    private var session: URLSession!

    private override init() {
        super.init()
        let config = URLSessionConfiguration.background(withIdentifier: Self.sessionIdentifier)
        config.isDiscretionary = false
        #if os(iOS)
        config.sessionSendsLaunchEvents = true
        #endif
        config.waitsForConnectivity = true
        self.session = URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }

    /// Hands an encrypted file on disk to iOS's `nsurlsessiond` daemon so the upload continues even if the app suspends.
    /// Supports structured task cancellation so pausing backup cancels the underlying upload task cleanly.
    func upload(
        fileURL: URL,
        request: URLRequest,
        onSendProgress: (@Sendable (Int64) -> Void)? = nil
    ) async throws -> (Data, HTTPURLResponse) {
        let task = session.uploadTask(with: request, fromFile: fileURL)
        let id = task.taskIdentifier
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { cont in
                let alreadyCancelled: Bool = lock.withLock {
                    if earlyCancelledTasks.remove(id) != nil {
                        return true
                    }
                    taskContinuations[id] = cont
                    taskBuffers[id] = Data()
                    if let onSendProgress {
                        taskProgress[id] = onSendProgress
                    }
                    return false
                }
                if alreadyCancelled {
                    task.cancel()
                    cont.resume(throwing: CancellationError())
                } else {
                    task.resume()
                }
            }
        } onCancel: {
            let pending: CheckedContinuation<(Data, HTTPURLResponse), Error>? = lock.withLock {
                taskProgress.removeValue(forKey: id)
                taskBuffers.removeValue(forKey: id)
                if let cont = taskContinuations.removeValue(forKey: id) {
                    return cont
                }
                earlyCancelledTasks.insert(id)
                return nil
            }
            task.cancel()
            pending?.resume(throwing: CancellationError())
        }
    }

    /// Called by `AppDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    func registerSystemCompletionHandler(identifier: String, handler: @escaping () -> Void) {
        lock.withLock { completionHandlers[identifier] = handler }
    }

    // MARK: - URLSessionDataDelegate & URLSessionTaskDelegate

    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        didSendBodyData bytesSent: Int64,
        totalBytesSent: Int64,
        totalBytesExpectedToSend: Int64
    ) {
        let cb = lock.withLock { taskProgress[task.taskIdentifier] }
        cb?(totalBytesSent)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            taskBuffers[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (cont, body) = lock.withLock {
            earlyCancelledTasks.remove(task.taskIdentifier)
            taskProgress.removeValue(forKey: task.taskIdentifier)
            return (
                taskContinuations.removeValue(forKey: task.taskIdentifier),
                taskBuffers.removeValue(forKey: task.taskIdentifier) ?? Data()
            )
        }
        guard let cont else { return }
        if let error {
            cont.resume(throwing: error)
        } else if let http = task.response as? HTTPURLResponse {
            cont.resume(returning: (body, http))
        } else {
            cont.resume(throwing: URLError(.badServerResponse))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let id = session.configuration.identifier ?? Self.sessionIdentifier
        let handler = lock.withLock { completionHandlers.removeValue(forKey: id) }
        if let handler {
            DispatchQueue.main.async { handler() }
        }
    }
}

/// `DriveTransport` that routes encrypted upload payloads through `BackgroundUploadSession` on iOS
/// so Google Drive chunks finish even if the user backgrounds the app mid-upload.
final class BackgroundDriveTransport: DriveTransport, @unchecked Sendable {
    private let foreground = URLSessionDriveTransport()
    /// Payloads >= 64 KiB are file-backed uploads handed to `nsurlsessiond` on iOS.
    private static let backgroundThreshold = 64 * 1024

    func send(_ request: URLRequest, body: Data?) async throws -> DriveHTTPResponse {
        try await send(request, body: body, onSendProgress: nil)
    }

    func send(_ request: URLRequest, body: Data?, onSendProgress: (@Sendable (Int64) -> Void)?) async throws -> DriveHTTPResponse {
        #if os(iOS)
        if let body, body.count >= Self.backgroundThreshold {
            let tempURL = FileManager.default.temporaryDirectory
                .appendingPathComponent("lelvo-bg-drive-\(UUID().uuidString).part")
            try body.write(to: tempURL, options: .atomic)
            defer { try? FileManager.default.removeItem(at: tempURL) }
            let (data, http) = try await BackgroundUploadSession.shared.upload(
                fileURL: tempURL,
                request: request,
                onSendProgress: onSendProgress
            )
            var headers: [String: String] = [:]
            for (k, v) in http.allHeaderFields {
                if let ks = k as? String, let vs = v as? String {
                    headers[ks.lowercased()] = vs
                }
            }
            return DriveHTTPResponse(status: http.statusCode, headers: headers, body: data)
        }
        #endif
        return try await foreground.send(request, body: body, onSendProgress: onSendProgress)
    }

    func receive(_ request: URLRequest, keeping range: Range<Int64>) async throws -> DriveHTTPResponse {
        try await foreground.receive(request, keeping: range)
    }
}

/// `S3Provider.Transport` that hands encrypted `.cgfe` object files directly to `nsurlsessiond` on iOS.
struct BackgroundS3Transport: S3Provider.Transport {
    private let foreground = S3Provider.URLSessionTransport()

    func send(_ request: URLRequest, body: Data?) async throws -> (statusCode: Int, headers: [String: String], body: Data) {
        try await foreground.send(request, body: body)
    }

    func sendFile(
        _ request: URLRequest,
        fileURL: URL,
        onSendProgress: (@Sendable (Int64) -> Void)?
    ) async throws -> (statusCode: Int, headers: [String: String], body: Data) {
        #if os(iOS)
        let (data, http) = try await BackgroundUploadSession.shared.upload(
            fileURL: fileURL,
            request: request,
            onSendProgress: onSendProgress
        )
        var headers: [String: String] = [:]
        for (k, v) in http.allHeaderFields {
            if let ks = k as? String, let vs = v as? String {
                headers[ks.lowercased()] = vs
            }
        }
        return (http.statusCode, headers, data)
        #else
        return try await foreground.sendFile(request, fileURL: fileURL, onSendProgress: onSendProgress)
        #endif
    }

    func downloadFile(
        _ request: URLRequest,
        to destination: URL,
        onProgress: (@Sendable (Int64) -> Void)?
    ) async throws -> (statusCode: Int, headers: [String: String]) {
        try await foreground.downloadFile(request, to: destination, onProgress: onProgress)
    }
}
