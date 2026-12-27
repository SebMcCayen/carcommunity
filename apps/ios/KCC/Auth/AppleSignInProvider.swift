import AuthenticationServices
import CryptoKit
import Foundation
import UIKit

/// The system RNG could not produce a sign-in nonce. Extremely rare; thrown
/// (rather than crashing) so the attempt fails gracefully as a generic,
/// reportable failure. PII-safe: carries nothing but its type name.
struct NonceGenerationError: Error {}

/// Production ``AppleIDTokenProvider``: drives `ASAuthorizationController`
/// per docs/auth-mobile-requirements.md — random nonce, SHA-256 hash in the
/// request, raw nonce returned with the identity token for the Firebase
/// exchange.
///
/// NOTE: the Sign in with Apple capability requires a paid Apple Developer
/// team, so until the membership exists (ADR-002) this flow fails at runtime;
/// development uses ``EmulatorAppleIDTokenProvider`` against the Firebase
/// Auth emulator instead.
final class AppleSignInProvider: NSObject, AppleIDTokenProvider, @unchecked Sendable {
    private struct AuthorizationAttempt {
        let id: UUID
        let controller: ASAuthorizationController
        // The controller holds weak references to its delegate and presentation context.
        let presentation: AppleSignInPresentation
        let rawNonce: String
        let continuation: CheckedContinuation<Result<AppleIDTokenPayload, Error>, Never>
    }

    private let lock = NSLock()
    private var pending: AuthorizationAttempt?
    private let presentationWindow: @MainActor @Sendable () -> UIWindow?
    private let performRequests: @MainActor @Sendable (ASAuthorizationController) -> Void

    init(
        presentationWindow: @escaping @MainActor @Sendable () -> UIWindow? = {
            UIApplication.shared.connectedScenes
                .compactMap { $0 as? UIWindowScene }
                .filter { $0.activationState == .foregroundActive }
                .compactMap(\.keyWindow)
                .first
        },
        performRequests: @escaping @MainActor @Sendable (ASAuthorizationController) -> Void = {
            $0.performRequests()
        }
    ) {
        self.presentationWindow = presentationWindow
        self.performRequests = performRequests
        super.init()
    }

    @MainActor
    func fetchAppleIDToken() async throws -> AppleIDTokenPayload {
        try Task.checkCancellation()
        // A tap interrupted by backgrounding can be retried on return.
        guard let window = presentationWindow() else { throw CancellationError() }

        let id = UUID()
        let nonce = try Self.randomNonce()
        let request = Self.makeAuthorizationRequest(nonce: nonce)
        let presentation = AppleSignInPresentation(window: window)
        let controller = ASAuthorizationController(authorizationRequests: [request])
        controller.delegate = self
        controller.presentationContextProvider = presentation

        let result: Result<AppleIDTokenPayload, Error> = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let accepted = lock.withLock {
                    guard pending == nil, !Task.isCancelled else { return false }
                    pending = AuthorizationAttempt(
                        id: id,
                        controller: controller,
                        presentation: presentation,
                        rawNonce: nonce,
                        continuation: continuation
                    )
                    return true
                }
                guard accepted else {
                    continuation.resume(returning: .failure(CancellationError()))
                    return
                }

                performRequests(controller)
            }
        } onCancel: {
            Task { @MainActor in
                guard let attempt = self.takeAttempt(where: { $0.id == id }) else { return }
                attempt.controller.cancel()
                attempt.continuation.resume(returning: .failure(CancellationError()))
            }
        }
        try Task.checkCancellation()
        return try result.get()
    }

    /// Apple authenticates the account; onboarding collects the public nickname.
    /// Request no contact information, including during deletion reauthentication.
    static func makeAuthorizationRequest(nonce: String) -> ASAuthorizationAppleIDRequest {
        let request = ASAuthorizationAppleIDProvider().createRequest()
        request.requestedScopes = []
        request.nonce = sha256(nonce)
        return request
    }

    /// Normalize the delegate's NSError bridge before diagnostics inspect its
    /// Swift type. Raw Apple errors can otherwise arrive as `NSError` and fall
    /// into the server's shared Unknown bucket. Reuse the already-allowlisted
    /// failure type; only app-authored codes enter private diagnostic metadata.
    /// Never copy an arbitrary domain, numeric code, userInfo, or message.
    static func signInError(from error: Error) -> Error {
        let source = error as NSError
        guard source.domain == ASAuthorizationErrorDomain else {
            return SignInFailedError(underlying: error, diagnosticCode: "appleProviderFailure")
        }
        let diagnosticCode: String
        switch source.code {
        case ASAuthorizationError.Code.canceled.rawValue:
            return SignInCancelledError()
        case ASAuthorizationError.Code.unknown.rawValue:
            diagnosticCode = "appleUnknown"
        case ASAuthorizationError.Code.invalidResponse.rawValue:
            diagnosticCode = "appleInvalidResponse"
        case ASAuthorizationError.Code.notHandled.rawValue:
            diagnosticCode = "appleNotHandled"
        case ASAuthorizationError.Code.failed.rawValue:
            diagnosticCode = "appleFailed"
        case ASAuthorizationError.Code.notInteractive.rawValue:
            diagnosticCode = "appleNotInteractive"
        default:
            // Future OS codes stay bounded without discarding the failure.
            diagnosticCode = "appleOther"
        }
        return SignInFailedError(underlying: error, diagnosticCode: diagnosticCode)
    }

    /// Only the matching controller or cancellation handler can consume an attempt.
    private func takeAttempt(where matches: (AuthorizationAttempt) -> Bool) -> AuthorizationAttempt? {
        lock.withLock {
            guard let pending, matches(pending) else { return nil }
            self.pending = nil
            return pending
        }
    }

    /// A cryptographically random URL-safe nonce (docs snippet's contract).
    ///
    /// - Throws: ``NonceGenerationError`` when the system RNG fails, so the
    ///   attempt surfaces as a normal sign-in failure instead of crashing.
    private static func randomNonce(length: Int = 32) throws -> String {
        var bytes = [UInt8](repeating: 0, count: length)
        let status = SecRandomCopyBytes(kSecRandomDefault, length, &bytes)
        guard status == errSecSuccess else { throw NonceGenerationError() }
        let charset = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._")
        return String(bytes.map { charset[Int($0) % charset.count] })
    }

    private static func sha256(_ input: String) -> String {
        SHA256.hash(data: Data(input.utf8))
            .map { String(format: "%02x", $0) }
            .joined()
    }
}

extension AppleSignInProvider: ASAuthorizationControllerDelegate {
    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithAuthorization authorization: ASAuthorization
    ) {
        guard let attempt = takeAttempt(where: { $0.controller === controller }) else { return }
        guard
            let credential = authorization.credential as? ASAuthorizationAppleIDCredential,
            let tokenData = credential.identityToken,
            let identityToken = String(data: tokenData, encoding: .utf8)
        else {
            attempt.continuation.resume(returning: .failure(SignInUnavailableError()))
            return
        }
        attempt.continuation.resume(returning: .success(AppleIDTokenPayload(
            identityToken: identityToken,
            rawNonce: attempt.rawNonce,
            authorizationCode: credential.authorizationCode.flatMap { String(data: $0, encoding: .utf8) },
            providerUserID: credential.user
        )))
    }

    func authorizationController(
        controller: ASAuthorizationController,
        didCompleteWithError error: Error
    ) {
        guard let attempt = takeAttempt(where: { $0.controller === controller }) else { return }
        attempt.continuation.resume(returning: .failure(Self.signInError(from: error)))
    }
}

@MainActor
private final class AppleSignInPresentation: NSObject, ASAuthorizationControllerPresentationContextProviding {
    private let window: UIWindow

    init(window: UIWindow) {
        self.window = window
    }

    func presentationAnchor(for controller: ASAuthorizationController) -> ASPresentationAnchor {
        window
    }
}

#if DEBUG
/// DEBUG-ONLY ``AppleIDTokenProvider`` for the Firebase Auth **emulator**,
/// which accepts unsigned identity tokens (it never verifies signatures).
/// Fabricates a structurally valid Apple ID token so the REAL repository
/// exchange path (`OAuthProvider.appleCredential` → `signIn`) is exercised
/// end-to-end without the Sign in with Apple entitlement or a paid Apple
/// membership. Active only when `FIREBASE_AUTH_EMULATOR_HOST` is set — never
/// in a production build (compiled out of Release entirely).
struct EmulatorAppleIDTokenProvider: AppleIDTokenProvider {
    let subject: String

    func fetchAppleIDToken() async throws -> AppleIDTokenPayload {
        let rawNonce = UUID().uuidString
        let header = ["alg": "none", "typ": "JWT"]
        let now = Int(Date().timeIntervalSince1970)
        let claims: [String: Any] = [
            "iss": "https://appleid.apple.com",
            "aud": "com.kungsbackacarcommunity.app",
            "sub": subject,
            "iat": now,
            "exp": now + 3600,
        ]
        let token = [try Self.base64URL(header), try Self.base64URL(claims), ""]
            .joined(separator: ".")
        return AppleIDTokenPayload(identityToken: token, rawNonce: rawNonce)
    }

    private static func base64URL(_ object: [String: Any]) throws -> String {
        let data = try JSONSerialization.data(withJSONObject: object)
        return data.base64EncodedString()
            .replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_")
            .replacingOccurrences(of: "=", with: "")
    }
}
#endif
