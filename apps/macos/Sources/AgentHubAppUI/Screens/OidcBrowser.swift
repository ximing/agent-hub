import AuthenticationServices
import AppKit
import Foundation

/// The auth callback arrives on SafariLaunchAgent's queue, not the main actor.
/// A `@MainActor` closure traps there (`dispatch_assert_queue`) and quits the app.
final class OidcBrowser: NSObject, ASWebAuthenticationPresentationContextProviding {
    private var session: ASWebAuthenticationSession?

    func presentationAnchor(for session: ASWebAuthenticationSession) -> ASPresentationAnchor {
        if Thread.isMainThread {
            return MainActor.assumeIsolated { Self.anchor() }
        }
        return DispatchQueue.main.sync {
            MainActor.assumeIsolated { Self.anchor() }
        }
    }

    func start(url: URL) async throws -> URL {
        try await withCheckedThrowingContinuation { continuation in
            let box = ResumeOnce()
            let handler = Self.handler(box: box, continuation: continuation)
            DispatchQueue.main.async {
                let auth = ASWebAuthenticationSession(url: url, callbackURLScheme: "agenthub", completionHandler: handler)
                auth.presentationContextProvider = self
                auth.prefersEphemeralWebBrowserSession = false
                self.session = auth
                if !auth.start() {
                    box.resume {
                        continuation.resume(throwing: URLError(.badServerResponse))
                    }
                }
            }
        }
    }

    private static func handler(
        box: ResumeOnce,
        continuation: CheckedContinuation<URL, any Error>
    ) -> (URL?, (any Error)?) -> Void {
        { callback, error in
            let failure = error.map { OidcCallbackError(message: $0.localizedDescription) }
            box.resume {
                if let callback {
                    continuation.resume(returning: callback)
                } else {
                    continuation.resume(throwing: failure ?? OidcCallbackError(message: "统一登录没有返回结果。"))
                }
            }
        }
    }

    @MainActor
    private static func anchor() -> ASPresentationAnchor {
        NSApplication.shared.keyWindow ?? NSApplication.shared.windows.first ?? ASPresentationAnchor()
    }
}

private struct OidcCallbackError: Error, LocalizedError {
    var message: String
    var errorDescription: String? { message }
}

private final class ResumeOnce: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func resume(_ body: () -> Void) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        guard first else { return }
        body()
    }
}
