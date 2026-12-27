import XCTest
import AuthenticationServices
import UIKit
@testable import KCC

final class AppleSignInProviderTests: XCTestCase {
    @MainActor
    func testRequestWithoutAnActiveWindowCancelsWithoutStartingAppleUI() async {
        let provider = AppleSignInProvider(presentationWindow: { nil }, performRequests: { _ in
            XCTFail("Apple authorization requires an active window")
        })

        do {
            _ = try await provider.fetchAppleIDToken()
            XCTFail("Expected interruption to cancel this attempt")
        } catch is CancellationError {
        } catch {
            XCTFail("Expected cancellation, received \(type(of: error))")
        }
    }

    @MainActor
    func testLateCallbackAfterCancellationCannotCompleteTheRetry() async throws {
        let requests = CapturedRequests()
        let window = UIWindow()
        let provider = AppleSignInProvider(presentationWindow: { window }, performRequests: { controller in
            requests.record(controller)
        })
        let initialCompleted = XCTestExpectation(description: "Initial request completes")
        let initial = Task {
            defer { initialCompleted.fulfill() }
            return try await provider.fetchAppleIDToken()
        }
        defer { initial.cancel() }
        guard await XCTWaiter.fulfillment(of: [requests.firstStarted], timeout: 2) == .completed else {
            return XCTFail("Initial request did not start")
        }
        let first = try XCTUnwrap(requests.controllers.first)
        XCTAssertTrue(first.presentationContextProvider?.presentationAnchor(for: first) === window)

        initial.cancel()
        guard await XCTWaiter.fulfillment(of: [initialCompleted], timeout: 2) == .completed else {
            return XCTFail("Task cancellation should resolve the initial request")
        }
        guard case .failure(let cancellation) = await initial.result, cancellation is CancellationError else {
            return XCTFail("Task cancellation should return the caller to idle")
        }

        let retryCompleted = XCTestExpectation(description: "Retry completes")
        let retry = Task {
            defer { retryCompleted.fulfill() }
            return try await provider.fetchAppleIDToken()
        }
        defer { retry.cancel() }
        guard await XCTWaiter.fulfillment(of: [requests.retryStarted], timeout: 2) == .completed else {
            return XCTFail("Retry did not start")
        }
        let second = try XCTUnwrap(requests.controllers.last)
        XCTAssertFalse(first === second)

        provider.authorizationController(controller: first, didCompleteWithError: NSError(
            domain: ASAuthorizationErrorDomain, code: ASAuthorizationError.Code.canceled.rawValue
        ))
        provider.authorizationController(controller: second, didCompleteWithError: NSError(
            domain: ASAuthorizationErrorDomain, code: ASAuthorizationError.Code.invalidResponse.rawValue
        ))
        guard await XCTWaiter.fulfillment(of: [retryCompleted], timeout: 2) == .completed else {
            return XCTFail("Retry did not receive its own completion")
        }
        guard case .failure(let error) = await retry.result else { return XCTFail("Expected matching response") }
        XCTAssertEqual((error as? SignInFailedError)?.diagnosticCode, "appleInvalidResponse")
    }

    func testAuthorizationDoesNotRequestNameOrEmailAndStillHashesNonce() {
        let request = AppleSignInProvider.makeAuthorizationRequest(nonce: "abc")

        XCTAssertEqual(request.requestedScopes, [])
        // SHA-256's known "abc" vector, independent of the implementation.
        XCTAssertEqual(request.nonce, "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testAppleNSErrorCodesHaveStableDiagnosticNames() throws {
        let cases: [(ASAuthorizationError.Code, String)] = [
            (.unknown, "appleUnknown"),
            (.invalidResponse, "appleInvalidResponse"),
            (.notHandled, "appleNotHandled"),
            (.failed, "appleFailed"),
            (.notInteractive, "appleNotInteractive")
        ]
        for (code, expected) in cases {
            let error = NSError(domain: ASAuthorizationErrorDomain, code: code.rawValue)
            let mapped = try XCTUnwrap(AppleSignInProvider.signInError(from: error) as? SignInFailedError)
            let details = SignInCoordinator.describeFailure(mapped, step: .credentialFetch)
            XCTAssertEqual(details.errorType, "SignInFailedError", "Uses an existing backend allowlist entry")
            XCTAssertEqual(details.statusCode, expected)
            XCTAssertEqual((mapped.underlying as NSError).code, code.rawValue)
        }
    }

    func testAppleUserCancellationIsDroppedForNSErrorAndTypedError() {
        let source = NSError(domain: ASAuthorizationErrorDomain, code: ASAuthorizationError.Code.canceled.rawValue)
        XCTAssertTrue(AppleSignInProvider.signInError(from: source) is SignInCancelledError)
        // Exercise the typed bridge as well as the delegate's NSError form.
        let typed = source as Error as? ASAuthorizationError
        XCTAssertNotNil(typed)
        if let typed { XCTAssertTrue(AppleSignInProvider.signInError(from: typed) is SignInCancelledError) }
    }

    func testOtherDomainsCannotMasqueradeAsAppleCancellation() throws {
        let source = NSError(domain: "synthetic.private-domain", code: ASAuthorizationError.Code.canceled.rawValue)
        let mapped = try XCTUnwrap(AppleSignInProvider.signInError(from: source) as? SignInFailedError)
        XCTAssertEqual(mapped.diagnosticCode, "appleProviderFailure")
    }

    func testFutureAppleCodesUseOneBoundedFallback() throws {
        for code in [Int.min, -1, 123456, Int.max] {
            let source = NSError(domain: ASAuthorizationErrorDomain, code: code)
            let mapped = try XCTUnwrap(AppleSignInProvider.signInError(from: source) as? SignInFailedError)
            XCTAssertEqual(mapped.diagnosticCode, "appleOther")
        }
    }

    @MainActor
    private final class CapturedRequests {
        let firstStarted = XCTestExpectation(description: "Initial request starts")
        let retryStarted = XCTestExpectation(description: "Retry starts")
        private(set) var controllers: [ASAuthorizationController] = []

        func record(_ controller: ASAuthorizationController) {
            controllers.append(controller)
            if controllers.count == 1 { firstStarted.fulfill() } else { retryStarted.fulfill() }
        }
    }
}
