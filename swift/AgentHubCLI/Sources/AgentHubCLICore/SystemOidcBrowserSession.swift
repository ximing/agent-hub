import AppKit
import AuthenticationServices
import AgentHubCore
import Foundation

/// Maps an authentication-session completion without opening a browser.
enum SystemOidcBrowserMapping {
    static func result(callback: URL?, error: (any Error)?) -> Result<URL, OidcBrowserError> {
        if let callback { return .success(callback) }
        guard let error else {
            return .failure(.failed("统一登录没有返回结果。"))
        }
        let ns = error as NSError
        let canceledDomain = ns.domain == ASWebAuthenticationSessionErrorDomain
            || ns.domain == ASWebAuthenticationSessionError.errorDomain
        if canceledDomain && ns.code == ASWebAuthenticationSessionError.Code.canceledLogin.rawValue {
            return .failure(.cancelled)
        }
        return .failure(.failed(OidcSecretText.redact(ns.localizedDescription)))
    }
}

/// Waits for one callback. A timeout cancels the session and reports the wait. It does not open a browser by itself.
enum OidcBrowserDeadline {
    static func failure(after timeout: Duration) -> OidcBrowserError {
        .failed("统一登录在 \(seconds(timeout)) 秒内没有返回，已取消这次系统认证会话。")
    }

    static func seconds(_ timeout: Duration) -> Int {
        let parts = timeout.components
        let whole = Int(parts.seconds)
        if parts.attoseconds > 0 { return max(1, whole + 1) }
        return max(1, whole)
    }

    static func race(
        timeout: Duration,
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        begin: @escaping @Sendable (@escaping (Result<URL, OidcBrowserError>) -> Void) -> () -> Void
    ) async throws -> URL {
        let gate = OidcCallbackGate()
        return try await withCheckedThrowingContinuation { continuation in
            let timeoutTask = Task {
                do { try await sleep(timeout) } catch { return }
                gate.timeout(OidcBrowserDeadline.failure(after: timeout), continuation: continuation)
            }
            let cancel = begin { result in
                timeoutTask.cancel()
                gate.finish(result, continuation: continuation)
            }
            gate.store(cancel)
        }
    }
}

/// A session event. It records the phase, the thread, and a sanitized error domain.
/// It never records a URL, an authorization code, or a token.
struct OidcBrowserTrace: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case start
        case callback
        case cancel
        case close
        /// System completion handler entered. It is recorded even when an earlier cancel already won.
        case settled
    }

    var kind: Kind
    var mainThread: Bool
    /// Start accepted the session, or a callback URL arrived. The URL itself is not stored.
    var signaled: Bool
    /// Monotonic milliseconds from the first trace in this process. Not a wall clock.
    var atMs: Int = 0
    /// Lease generation. It orders start and close across sessions in one process.
    var generation: Int = 0
    /// Authentication error domain restricted to a safe alphabet, or nil. Never a URL.
    var errorDomain: String? = nil
    var errorCode: Int? = nil
}

enum OidcTraceClock {
    private static let origin = ContinuousClock.now

    static func millis() -> Int {
        let parts = origin.duration(to: .now).components
        let millis = (parts.seconds * 1_000) + (parts.attoseconds / 1_000_000_000_000_000)
        return Int(clamping: millis)
    }
}

/// Keeps an error domain that cannot carry a URL, code, or token.
enum OidcTraceErrorDomain {
    static func sanitize(_ domain: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "._-"))
        let safe = !domain.isEmpty && domain.count <= 80 && domain.unicodeScalars.allSatisfy { allowed.contains($0) }
        return safe ? domain : "other"
    }

    static func classify(_ error: (any Error)?) -> (domain: String?, code: Int?) {
        guard let error else { return (nil, nil) }
        let ns = error as NSError
        return (sanitize(ns.domain), ns.code)
    }
}

enum OidcSessionGeneration {
    private static let box = OidcSessionGenerationBox()

    static func allocate() -> Int { box.allocate() }
}

private final class OidcSessionGenerationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var current = 0

    func allocate() -> Int {
        lock.lock()
        defer { lock.unlock() }
        current += 1
        return current
    }
}

/// Receives `agenthub://oidc/callback` while the session is active. It does not hand the URL to Launch Services.
/// Accessory activation and the anchor window exist only while `start` is running, which is `auth oidc-login`.
final class SystemOidcBrowserSession: OidcBrowserLaunching, @unchecked Sendable {
    static let callbackScheme = OidcStart.callbackScheme
    static let callbackTimeout: Duration = .seconds(5 * 60)

    let timeout: Duration
    let trace: @Sendable (OidcBrowserTrace) -> Void

    init(timeout: Duration = SystemOidcBrowserSession.callbackTimeout, trace: @escaping @Sendable (OidcBrowserTrace) -> Void = { _ in }) {
        self.timeout = timeout
        self.trace = trace
    }

    func start(url: URL) async throws -> URL {
        let lease = OidcPlatformLease(trace: trace)
        let box = OidcFinishBox()
        // The system invokes this on SafariLaunchAgent's queue. A closure formed inside
        // MainActor.assumeIsolated is main-actor isolated and traps on that queue.
        let completion: @Sendable (URL?, (any Error)?) -> Void = Self.completion(lease: lease, box: box)
        let failedStart: @Sendable (Result<URL, OidcBrowserError>) -> Void = Self.finish(box)
        return try await withTaskCancellationHandler {
            try await OidcBrowserDeadline.race(timeout: timeout) { finish in
                box.store(finish)
                DispatchQueue.main.async {
                    MainActor.assumeIsolated {
                        let auth = ASWebAuthenticationSession(
                            url: url,
                            callbackURLScheme: Self.callbackScheme,
                            completionHandler: completion
                        )
                        lease.begin(auth, finish: failedStart)
                    }
                }
                return { lease.cancelForTimeout() }
            }
        } onCancel: {
            lease.cancelForCaller()
            box.call(.failure(.cancelled))
        }
    }

    nonisolated private static func completion(lease: OidcPlatformLease, box: OidcFinishBox) -> @Sendable (URL?, (any Error)?) -> Void {
        { callback, error in
            lease.complete(callback: callback, error: error) { box.call($0) }
        }
    }

    nonisolated private static func finish(_ box: OidcFinishBox) -> @Sendable (Result<URL, OidcBrowserError>) -> Void {
        { box.call($0) }
    }
}

private final class OidcFinishBox: @unchecked Sendable {
    private let lock = NSLock()
    private var finish: ((Result<URL, OidcBrowserError>) -> Void)?

    func store(_ finish: @escaping (Result<URL, OidcBrowserError>) -> Void) {
        lock.lock()
        self.finish = finish
        lock.unlock()
    }

    func call(_ result: Result<URL, OidcBrowserError>) {
        lock.lock()
        let finish = self.finish
        self.finish = nil
        lock.unlock()
        finish?(result)
    }
}

private final class OidcCallbackGate: @unchecked Sendable {
    private let lock = NSLock()
    private var cancel: (() -> Void)?
    private var timedOut = false
    private var done = false

    func store(_ cancel: @escaping () -> Void) {
        lock.lock()
        self.cancel = cancel
        let fire = timedOut
        lock.unlock()
        if fire { cancel() }
    }

    func timeout(_ error: OidcBrowserError, continuation: CheckedContinuation<URL, any Error>) {
        lock.lock()
        timedOut = true
        let cancel = self.cancel
        let first = !done
        if first { done = true }
        lock.unlock()
        cancel?()
        guard first else { return }
        continuation.resume(throwing: error)
    }

    func finish(_ result: Result<URL, OidcBrowserError>, continuation: CheckedContinuation<URL, any Error>) {
        lock.lock()
        let first = !done && !timedOut
        if first { done = true }
        lock.unlock()
        guard first else { return }
        continuation.resume(with: result)
    }
}

/// One system session. `cancelForTimeout` runs before the continuation fails, and a late callback cannot replace that failure.
private final class OidcPlatformLease: @unchecked Sendable {
    private let lock = NSLock()
    private let trace: @Sendable (OidcBrowserTrace) -> Void
    private let generation: Int
    private var anchor: OidcPresentationAnchor?
    private var session: ASWebAuthenticationSession?
    private var closed = false
    private var timedOut = false
    private var delivered = false
    private var didTraceCancel = false
    private var didTraceSettled = false

    init(trace: @escaping @Sendable (OidcBrowserTrace) -> Void) {
        self.trace = trace
        self.generation = OidcSessionGeneration.allocate()
    }

    private func emit(_ kind: OidcBrowserTrace.Kind, signaled: Bool, error: (any Error)? = nil) {
        let classified = OidcTraceErrorDomain.classify(error)
        trace(OidcBrowserTrace(
            kind: kind,
            mainThread: Thread.isMainThread,
            signaled: signaled,
            atMs: OidcTraceClock.millis(),
            generation: generation,
            errorDomain: classified.domain,
            errorCode: classified.code
        ))
    }

    func begin(_ auth: ASWebAuthenticationSession, finish: @escaping (Result<URL, OidcBrowserError>) -> Void) {
        dispatchPrecondition(condition: .onQueue(.main))
        lock.lock()
        let abandon = closed || timedOut
        lock.unlock()
        if abandon {
            finish(.failure(.cancelled))
            return
        }
        let anchor = MainActor.assumeIsolated { () -> OidcPresentationAnchor in
            let anchor = OidcPresentationAnchor()
            anchor.open()
            return anchor
        }
        auth.presentationContextProvider = anchor
        // On this machine, Chrome 158 is the default authentication browser. A shared session
        // returns from start and does not load the URL; an ephemeral session on this same
        // anchor does. That is this configuration, not every Chrome install. The ephemeral
        // session does not reuse the shared browser login state.
        auth.prefersEphemeralWebBrowserSession = true
        lock.lock()
        let abandonAfterCreate = closed || timedOut
        if !abandonAfterCreate {
            self.anchor = anchor
            session = auth
        }
        lock.unlock()
        if abandonAfterCreate {
            MainActor.assumeIsolated { anchor.close() }
            finish(.failure(.cancelled))
            return
        }
        let started = auth.start()
        emit(.start, signaled: started)
        if !started {
            close()
            finish(.failure(.failed("统一登录没有打开。")))
        }
    }

    func cancelForTimeout() {
        lock.lock()
        timedOut = true
        lock.unlock()
        endLocally()
    }

    func cancelForCaller() {
        endLocally()
    }

    private func endLocally() {
        noteCancel()
        close()
    }

    func complete(callback: URL?, error: (any Error)?, finish: @escaping (Result<URL, OidcBrowserError>) -> Void) {
        lock.lock()
        let timedOut = self.timedOut
        let first = !delivered
        if first { delivered = true }
        let traceSettled = !didTraceSettled
        if traceSettled { didTraceSettled = true }
        lock.unlock()
        close()
        if traceSettled {
            // Domain and code only. A callback URL is not a trace field.
            emit(.settled, signaled: callback != nil, error: callback == nil ? error : nil)
        }
        guard first, !timedOut else { return }
        if callback != nil {
            emit(.callback, signaled: true)
        } else if isCanceled(error) {
            noteCancel(error)
        } else {
            emit(.callback, signaled: false, error: error)
        }
        finish(SystemOidcBrowserMapping.result(callback: callback, error: error))
    }

    private func noteCancel(_ error: (any Error)? = nil) {
        lock.lock()
        let first = !didTraceCancel
        didTraceCancel = true
        lock.unlock()
        guard first else { return }
        emit(.cancel, signaled: false, error: error)
    }

    private func isCanceled(_ error: (any Error)?) -> Bool {
        guard let error else { return false }
        let ns = error as NSError
        let domain = ns.domain == ASWebAuthenticationSessionErrorDomain
            || ns.domain == ASWebAuthenticationSessionError.errorDomain
        return domain && ns.code == ASWebAuthenticationSessionError.Code.canceledLogin.rawValue
    }

    private func close() {
        lock.lock()
        let anchor = self.anchor
        let session = self.session
        let first = !closed
        closed = true
        self.anchor = nil
        self.session = nil
        lock.unlock()
        guard first else { return }
        let cancelledSession = session != nil
        let work = {
            session?.cancel()
            MainActor.assumeIsolated { anchor?.close() }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.sync(execute: work)
        }
        emit(.close, signaled: cancelledSession)
    }
}

private final class OidcPresentationAnchor: NSObject, ASWebAuthenticationPresentationContextProviding, @unchecked Sendable {
    private var window: NSWindow?
    private var previousPolicy: NSApplication.ActivationPolicy?

    func open() {
        dispatchPrecondition(condition: .onQueue(.main))
        let app = NSApplication.shared
        let previous = app.activationPolicy()
        if previous == .prohibited, app.setActivationPolicy(.accessory) {
            previousPolicy = previous
        }
        app.activate()
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 1, height: 1),
            styleMask: [.borderless],
            backing: .buffered,
            defer: false
        )
        window.isReleasedWhenClosed = false
        window.level = .floating
        window.orderFrontRegardless()
        self.window = window
    }

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if Thread.isMainThread { return currentWindow() }
        return DispatchQueue.main.sync { self.currentWindow() }
    }

    func close() {
        let work = {
            self.window?.orderOut(nil)
            self.window?.close()
            self.window = nil
            if let previous = self.previousPolicy {
                _ = NSApplication.shared.setActivationPolicy(previous)
                self.previousPolicy = nil
            }
        }
        if Thread.isMainThread {
            work()
        } else {
            DispatchQueue.main.sync(execute: work)
        }
    }

    private func currentWindow() -> ASPresentationAnchor {
        dispatchPrecondition(condition: .onQueue(.main))
        return window ?? ASPresentationAnchor()
    }
}
