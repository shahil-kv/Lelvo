import Foundation
import os

/// System background HTTP upload manager (`URLSessionConfiguration.background` / `nsurlsessiond`).
/// Allows encrypted Google Drive and S3 `.cgfe` files to finish uploading even after iOS suspends the app
/// (the same system mechanism Google Photos and Ente Photos use on iOS).
/// Telegram uses TDLib's in-process MTProto socket and relies on `BGProcessingTask` instead.
final class BackgroundUploadSession: NSObject, URLSessionDataDelegate, URLSessionTaskDelegate, URLSessionDelegate, @unchecked Sendable {
    static let shared = BackgroundUploadSession()
    static let sessionIdentifier = "app.lelvo.background-upload"

    private let lock = OSAllocatedUnfairLock()
    private var completionHandlers: [String: @Sendable () -> Void] = [:]
    private var taskContinuations: [Int: CheckedContinuation<(Data, HTTPURLResponse), Error>] = [:]
    private var taskBuffers: [Int: Data] = [:]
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
    func upload(fileURL: URL, request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await withCheckedThrowingContinuation { cont in
            let task = session.uploadTask(with: request, fromFile: fileURL)
            lock.withLock {
                taskContinuations[task.taskIdentifier] = cont
                taskBuffers[task.taskIdentifier] = Data()
            }
            task.resume()
        }
    }

    /// Called by `AppDelegate.application(_:handleEventsForBackgroundURLSession:completionHandler:)`.
    func registerSystemCompletionHandler(identifier: String, handler: @escaping @Sendable () -> Void) {
        lock.withLock { completionHandlers[identifier] = handler }
    }

    // MARK: - URLSessionDataDelegate & URLSessionTaskDelegate

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock {
            taskBuffers[dataTask.taskIdentifier, default: Data()].append(data)
        }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (cont, body) = lock.withLock {
            (taskContinuations.removeValue(forKey: task.taskIdentifier),
             taskBuffers.removeValue(forKey: task.taskIdentifier) ?? Data())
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
