// SPDX-License-Identifier: LicenseRef-Akroa
import Foundation

/// Sends a recording's sound through a session that iOS itself runs. The upload goes on after the
/// app has left the screen, and after iOS has closed the app to free memory. When it ends, iOS
/// wakes the app for a few seconds, and the upload queue confirms it and hands over the next one.
///
/// The queue is safe to repeat: every round starts by asking the server which tracks it still
/// misses. So an upload that ended while nobody was waiting for it is simply found done.
final class BackgroundUploads: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    static let shared = BackgroundUploads()
    static let identifier = "dev.akroa.ios.uploads"

    private let lock = NSLock()
    private var waiting: [Int: CheckedContinuation<(Data, URLResponse), Error>] = [:]
    private var answers: [Int: Data] = [:]
    private var iosIsWaiting: (() -> Void)?
    private var allowMobile = false

    /// Called on the main thread when iOS woke the app for uploads. It is given what to call when done.
    var onWake: ((@escaping () -> Void) -> Void)?

    /// "Only on Wi-Fi" has to hold while the app is not there to check, so each upload carries it.
    var mobileDataAllowed: Bool {
        get { lock.withLock { allowMobile } }
        set { lock.withLock { allowMobile = newValue } }
    }

    private lazy var session: URLSession = {
        let config = URLSessionConfiguration.background(withIdentifier: Self.identifier)
        config.sessionSendsLaunchEvents = true
        // Not "when iOS feels like it": the owner pressed Stop and expects it on the server.
        config.isDiscretionary = false
        // One file gets six hours, waiting for Wi-Fi included. After that the queue tries again.
        config.timeoutIntervalForResource = 6 * 3600
        return URLSession(configuration: config, delegate: self, delegateQueue: nil)
    }()

    /// Joins the session iOS kept, so uploads that ended while the app was closed are heard.
    func attach() { _ = session }

    func upload(_ request: URLRequest, file: URL) async throws -> (Data, URLResponse) {
        var request = request
        request.allowsExpensiveNetworkAccess = mobileDataAllowed
        let key = request.url?.absoluteString ?? ""
        // An earlier run of the app may have left this very upload going. It is joined, not sent twice.
        let running = await session.allTasks.first { $0.taskDescription == key && $0.state == .running }
        let task = running ?? session.uploadTask(with: request, fromFile: file)
        task.taskDescription = key
        return try await withCheckedThrowingContinuation { continuation in
            lock.withLock { waiting[task.taskIdentifier] = continuation }
            if running == nil { task.resume() }
        }
    }

    /// iOS started or woke the app because uploads ended.
    func woke(then done: @escaping () -> Void) {
        lock.withLock { iosIsWaiting = done }
        attach()
    }

    // MARK: what the session reports

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        lock.withLock { answers[dataTask.taskIdentifier, default: Data()].append(data) }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        let (continuation, body) = lock.withLock {
            (waiting.removeValue(forKey: task.taskIdentifier), answers.removeValue(forKey: task.taskIdentifier) ?? Data())
        }
        // Nobody waiting: the app was closed meanwhile. The queue's next round asks the server.
        guard let continuation else { return }
        if let error {
            continuation.resume(throwing: error)
        } else if let response = task.response {
            continuation.resume(returning: (body, response))
        } else {
            continuation.resume(throwing: URLError(.badServerResponse))
        }
    }

    func urlSessionDidFinishEvents(forBackgroundURLSession session: URLSession) {
        let done = lock.withLock { () -> (() -> Void)? in
            defer { iosIsWaiting = nil }
            return iosIsWaiting
        }
        guard let done else { return }
        DispatchQueue.main.async { [onWake] in
            if let onWake { onWake(done) } else { done() }
        }
    }
}
