# iOS Apple authorization failure

Tracks [#1343](https://github.com/SebMcCayen/carcommunity/issues/1343). Production diagnostics confirm the reported failure category in the public iOS 1.0.0 (build 20) release. The app received Apple's unknown authorization error during credential fetch, before the Firebase exchange. Apple's error category does not identify a root cause.

## Authorization lifecycle correction

The existing provider selects the first key window among connected scenes and accepts delegates from any controller. If an earlier controller reports after a canceled request and retry, its callback can complete the new request. The candidate binds the Apple sheet to a foreground-active key window and pairs the nonce and continuation with the controller that starts the request. Task cancellation ends that controller's request and lets the user retry from the same screen. The provider serves sign-in and account-deletion reauthentication.

The lifecycle defects are established in source. Their relationship to Apple's unknown authorization error requires a physical iPhone test with the shipped build and a signed candidate. The existing Firebase Auth emulator suite uses a simulated Apple credential.

## Acceptance

- Keep the system sign-in sheet and existing retry action. One tap should start one request, and dismissing the sheet should return to a retryable idle state.
- Compare first sign-in, returning sign-in, interruption, cancellation and retry, and account-deletion reauthentication with a dedicated test identity.
- Preserve the existing Apple consent scopes and Firebase credential verification. Diagnostics should retain only allowlisted phase and result categories.
