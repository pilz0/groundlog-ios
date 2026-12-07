import Foundation

#if canImport(FoundationNetworking)
    import FoundationNetworking
#endif

struct HTTPResult: Sendable {
    let status: Int
    let body: Data
}

protocol HTTPTransport: Sendable {
    func send(_ request: URLRequest, limit: Int) async throws -> HTTPResult
}

/// All clients reuse one connection pool. Authentication stays on individual requests.
struct PrivateTransport: HTTPTransport {
    private static let shared = SessionPool(configuration: .ephemeral)
    private let pool: SessionPool

    init() { pool = Self.shared }
    init(configuration: URLSessionConfiguration) { pool = SessionPool(configuration: configuration) }

    func send(_ request: URLRequest, limit: Int) async throws -> HTTPResult {
        try await pool.send(request, limit: limit)
    }
}

private final class SessionPool: Sendable {
    private let responses = Responses()
    private let session: URLSession

    init(configuration: URLSessionConfiguration) {
        configuration.httpShouldSetCookies = false
        configuration.httpCookieStorage = nil
        configuration.urlCredentialStorage = nil
        configuration.urlCache = nil
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.timeoutIntervalForRequest = 120
        configuration.timeoutIntervalForResource = 180
        session = URLSession(configuration: configuration, delegate: responses, delegateQueue: nil)
    }

    deinit { session.invalidateAndCancel() }

    func send(_ request: URLRequest, limit: Int) async throws -> HTTPResult {
        try Task.checkCancellation()
        let task = session.dataTask(with: request)
        let result = try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                responses.register(task.taskIdentifier, limit: limit, continuation: continuation)
                task.resume()
                // Covers cancellation that happened between creating the task and registering it.
                if Task.isCancelled { responses.cancel(task) }
            }
        } onCancel: {
            responses.cancel(task)
        }
        try Task.checkCancellation()
        return result
    }
}

private final class Responses: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private final class Pending {
        let limit: Int
        let completion: CheckedContinuation<HTTPResult, Error>
        var body = Data()
        var failure: Error?

        init(limit: Int, completion: CheckedContinuation<HTTPResult, Error>) {
            self.limit = limit
            self.completion = completion
        }
    }

    // The delegate queue delivers events in order. The lock also protects registration
    // and cancellation from arbitrary Swift tasks on other executors.
    private let lock = NSLock()
    private var active: [Int: Pending] = [:]

    func register(_ id: Int, limit: Int, continuation: CheckedContinuation<HTTPResult, Error>) {
        lock.withLock { active[id] = Pending(limit: limit, completion: continuation) }
    }

    func cancel(_ task: URLSessionTask) {
        let registered = lock.withLock {
            guard let item = active[task.taskIdentifier] else { return false }
            item.failure = CancellationError()
            return true
        }
        if registered { task.cancel() }
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping (URLSession.ResponseDisposition) -> Void
    ) {
        let accept = lock.withLock {
            guard let item = active[dataTask.taskIdentifier], item.failure == nil else { return false }
            if response.expectedContentLength > Int64(item.limit) {
                item.failure = GroundlogError.responseTooLarge
                return false
            }
            return true
        }
        completionHandler(accept ? .allow : .cancel)
    }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        let cancel = lock.withLock {
            guard let item = active[dataTask.taskIdentifier], item.failure == nil else { return false }
            guard data.count <= item.limit - item.body.count else {
                item.failure = GroundlogError.responseTooLarge
                return true
            }
            item.body.append(data)
            return false
        }
        if cancel { dataTask.cancel() }
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        guard let item = lock.withLock({ active.removeValue(forKey: task.taskIdentifier) }) else { return }
        if let failure = item.failure ?? error {
            item.completion.resume(throwing: failure)
        } else if let response = task.response as? HTTPURLResponse {
            item.completion.resume(returning: HTTPResult(status: response.statusCode, body: item.body))
        } else {
            item.completion.resume(throwing: GroundlogError.invalidResponse)
        }
    }
}
