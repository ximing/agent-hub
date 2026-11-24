import Foundation

public struct HTTPReadBudget: Equatable, Sendable {
    public let maxBytes: Int
    public let deadline: Duration

    public init(maxBytes: Int, deadline: Duration = .seconds(120)) {
        self.maxBytes = maxBytes
        self.deadline = deadline
    }

    public static let gitHubBlob = HTTPReadBudget(maxBytes: 1_048_576)
    public static let gitHubTree = HTTPReadBudget(maxBytes: 8_388_608)
    public static let artifactEnvelope = HTTPReadBudget(maxBytes: 67_108_864)
}

public struct BoundedHTTPResponse: Sendable {
    public let data: Data
    public let response: HTTPURLResponse
    /// Bytes delivered by URLSession, after any content decoding, rather than wire bytes.
    public let receivedBytes: Int

    public init(data: Data, response: HTTPURLResponse, receivedBytes: Int) {
        self.data = data
        self.response = response
        self.receivedBytes = receivedBytes
    }
}

public protocol BoundedHTTPTransport: Sendable {
    func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse
}

public enum HTTPTransportError: Error, Equatable, Sendable {
    case invalidBudget
    case nonHTTPResponse
    case declaredBodyTooLarge(limit: Int, declaredBytes: Int64)
    case bodyTooLarge(limit: Int, receivedBytes: Int)
    case deadlineExceeded
    case disallowedURL
    case redirectRejected
    case tooManyRedirects
    case network(URLError.Code)
}

extension HTTPTransportError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .invalidBudget: "Invalid HTTP read budget."
        case .nonHTTPResponse: "Response was not HTTP."
        case .declaredBodyTooLarge: "Declared HTTP body exceeds the read budget."
        case .bodyTooLarge: "Received HTTP body exceeds the read budget."
        case .deadlineExceeded: "HTTP read deadline exceeded."
        case .disallowedURL: "HTTP destination is not allowed."
        case .redirectRejected: "HTTP redirect origin is not allowed."
        case .tooManyRedirects: "HTTP redirect limit exceeded."
        case .network(let code): URLError(code).localizedDescription
        }
    }
}

public final class URLSessionBoundedHTTPTransport: BoundedHTTPTransport, Sendable {
    public let session: URLSession
    private let delegate: BoundedSessionDelegate
    private let policy: NetworkSessionPolicy
    private let diagnostics: any DiagnosticSink

    public init(
        policy: NetworkSessionPolicy, protocolClasses: [AnyClass]? = nil,
        diagnostics: any DiagnosticSink = OSLogDiagnosticSink()
    ) {
        self.policy = policy
        self.diagnostics = diagnostics
        let delegate = BoundedSessionDelegate()
        self.delegate = delegate
        self.session = URLSession(
            configuration: NetworkSessionFactory.configuration(bounded: true, protocolClasses: protocolClasses),
            delegate: delegate, delegateQueue: nil
        )
    }

    deinit { session.invalidateAndCancel() }

    public func read(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse {
        let start = ContinuousClock.now
        do {
            let result = try await readRequest(request, budget: budget)
            diagnostics.record(DiagnosticEvent(
                category: policy.purpose.diagnosticCategory, action: .boundedRead,
                phase: result.response.statusCode >= 400 ? .failed : .succeeded,
                errorCode: result.response.statusCode >= 400 ? .httpStatus : nil,
                httpStatus: result.response.statusCode,
                elapsedMilliseconds: DiagnosticEvent.elapsedMilliseconds(since: start), byteCount: result.receivedBytes,
                requestId: request.value(forHTTPHeaderField: "X-Request-ID")
            ))
            return result
        } catch {
            let code = DiagnosticErrorCode.classify(error)
            var receivedBytes: Int?
            if case let .bodyTooLarge(_, bytes) = error as? HTTPTransportError { receivedBytes = bytes }
            diagnostics.record(DiagnosticEvent(
                category: policy.purpose.diagnosticCategory, action: .boundedRead,
                phase: code == .canceled ? .canceled : .failed, errorCode: code,
                elapsedMilliseconds: DiagnosticEvent.elapsedMilliseconds(since: start), byteCount: receivedBytes,
                requestId: request.value(forHTTPHeaderField: "X-Request-ID")
            ))
            throw error
        }
    }

    private func readRequest(_ request: URLRequest, budget: HTTPReadBudget) async throws -> BoundedHTTPResponse {
        try Task.checkCancellation()
        guard budget.maxBytes >= 0, budget.deadline > .zero else { throw HTTPTransportError.invalidBudget }
        let prepared = try policy.prepare(request)
        let state = BoundedReadState(budget: budget, policy: policy, request: prepared, owner: delegate)
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                state.start(session: session, request: prepared, continuation: continuation)
            }
        } onCancel: {
            state.finish(.failure(CancellationError()), cancel: true)
        }
    }
}

private final class BoundedSessionDelegate: NSObject, URLSessionDataDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var reads: [Int: BoundedReadState] = [:]

    func register(_ state: BoundedReadState, taskID: Int) { lock.withLock { reads[taskID] = state } }
    func remove(_ taskID: Int) { _ = lock.withLock { reads.removeValue(forKey: taskID) } }
    private func read(_ task: URLSessionTask) -> BoundedReadState? { lock.withLock { reads[task.taskIdentifier] } }

    func urlSession(
        _ session: URLSession, dataTask: URLSessionDataTask, didReceive response: URLResponse,
        completionHandler: @escaping @Sendable (URLSession.ResponseDisposition) -> Void
    ) { completionHandler(read(dataTask)?.receive(response) == true ? .allow : .cancel) }

    func urlSession(_ session: URLSession, dataTask: URLSessionDataTask, didReceive data: Data) {
        read(dataTask)?.receive(data)
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
        read(task)?.complete(error)
    }

    func urlSession(
        _ session: URLSession, task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
        completionHandler: @escaping @Sendable (URLRequest?) -> Void
    ) { completionHandler(read(task)?.redirect(request, response: response)) }

    func urlSession(
        _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        completionHandler(challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust
            ? .performDefaultHandling : .cancelAuthenticationChallenge, nil)
    }
}

/// All transitions share a lock; completion, cancellation, deadline and limit can win only once.
private final class BoundedReadState: @unchecked Sendable {
    private let lock = NSLock()
    private let budget: HTTPReadBudget
    private weak var owner: BoundedSessionDelegate?
    private var continuation: CheckedContinuation<BoundedHTTPResponse, any Error>?
    private var task: URLSessionDataTask?
    private var timer: Task<Void, Never>?
    private var terminal = false
    private var earlyResult: Result<BoundedHTTPResponse, any Error>?
    private var data = Data()
    private var response: HTTPURLResponse?
    private var receivedBytes = 0
    private var redirects: HTTPRedirectChain

    init(budget: HTTPReadBudget, policy: NetworkSessionPolicy, request: URLRequest, owner: BoundedSessionDelegate) {
        self.budget = budget
        self.redirects = HTTPRedirectChain(policy: policy, request: request)
        self.owner = owner
    }

    func start(
        session: URLSession, request: URLRequest,
        continuation: CheckedContinuation<BoundedHTTPResponse, any Error>
    ) {
        lock.withLock {
            if let earlyResult {
                self.earlyResult = nil
                continuation.resume(with: earlyResult)
                return
            }
            self.continuation = continuation
            let task = session.dataTask(with: request)
            self.task = task
            owner?.register(self, taskID: task.taskIdentifier)
            let deadline = ContinuousClock.now.advanced(by: budget.deadline)
            timer = Task { [weak self] in
                do {
                    try await ContinuousClock().sleep(until: deadline)
                    self?.finish(.failure(HTTPTransportError.deadlineExceeded), cancel: true)
                } catch { /* The winning terminal transition cancels this timer. */ }
            }
            task.resume()
        }
    }

    func receive(_ response: URLResponse) -> Bool {
        guard let http = response as? HTTPURLResponse else {
            finish(.failure(HTTPTransportError.nonHTTPResponse), cancel: true)
            return false
        }
        // A header can reject early, but never establishes the actual byte count.
        if http.expectedContentLength > Int64(budget.maxBytes) {
            finish(.failure(HTTPTransportError.declaredBodyTooLarge(
                limit: budget.maxBytes, declaredBytes: http.expectedContentLength
            )), cancel: true)
            return false
        }
        return lock.withLock {
            guard !terminal else { return false }
            self.response = http
            return true
        }
    }

    func receive(_ chunk: Data) {
        let cleanup: Cleanup? = lock.withLock {
            guard !terminal else { return nil }
            let (total, overflow) = receivedBytes.addingReportingOverflow(chunk.count)
            receivedBytes = overflow ? Int.max : total
            guard !overflow, receivedBytes <= budget.maxBytes else {
                return claim(.failure(HTTPTransportError.bodyTooLarge(limit: budget.maxBytes, receivedBytes: receivedBytes)))
            }
            data.append(chunk)
            return nil
        }
        release(cleanup, cancel: true)
    }

    func redirect(_ request: URLRequest, response: HTTPURLResponse) -> URLRequest? {
        let result: Result<URLRequest, any Error>? = lock.withLock {
            guard !terminal else { return nil }
            return Result {
                guard let source = response.url else { throw HTTPTransportError.redirectRejected }
                return try redirects.follow(request, from: source)
            }
        }
        switch result {
        case .success(let request): return request
        case .failure(let error): finish(.failure(error), cancel: true); return nil
        case nil: return nil
        }
    }

    func complete(_ error: (any Error)?) {
        if let error { finish(.failure(error), cancel: false); return }
        let cleanup: Cleanup? = lock.withLock {
            guard let response else { return claim(.failure(HTTPTransportError.nonHTTPResponse)) }
            return claim(.success(BoundedHTTPResponse(data: data, response: response, receivedBytes: receivedBytes)))
        }
        release(cleanup, cancel: false)
    }

    func finish(_ result: Result<BoundedHTTPResponse, any Error>, cancel: Bool) {
        release(lock.withLock { claim(result) }, cancel: cancel)
    }

    private typealias Cleanup = (
        CheckedContinuation<BoundedHTTPResponse, any Error>?, URLSessionDataTask?, Task<Void, Never>?,
        Result<BoundedHTTPResponse, any Error>
    )

    /// Called only with the lock held, so checking a limit and winning completion are atomic.
    private func claim(_ result: Result<BoundedHTTPResponse, any Error>) -> Cleanup? {
        guard !terminal else { return nil }
        terminal = true
        if continuation == nil { earlyResult = result }
        let cleanup: Cleanup = (continuation, task, timer, result)
        continuation = nil
        task = nil
        timer = nil
        data = Data()
        response = nil
        return cleanup
    }

    private func release(_ cleanup: Cleanup?, cancel: Bool) {
        guard let (continuation, task, timer, result) = cleanup else { return }
        if cancel { task?.cancel() }
        timer?.cancel()
        if let task { owner?.remove(task.taskIdentifier) }
        continuation?.resume(with: result)
    }
}
