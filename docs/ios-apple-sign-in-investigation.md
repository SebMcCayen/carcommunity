# iOS Apple authorization failure

Tracks [#1343](https://github.com/SebMcCayen/carcommunity/issues/1343). Production diagnostics confirm the reported failure category in the public iOS 1.0.0 (build 20) release. The app received Apple's unknown authorization error during credential fetch, before the Firebase exchange. Apple's error category does not identify a root cause.

## Starting point

- Check whether the system authorization sheet is requested from the active sign-in window after cold launch, returning to the app, or dismissing an earlier sheet. The provider currently picks the first key window among connected scenes.
- Check whether each system callback still belongs to the current authorization request, including after cancellation and a user-initiated retry. The provider also serves the account-deletion reauthentication flow.
- Test on a physical iPhone using the shipped build and a configured candidate. The existing Firebase Auth emulator suite exercises exchange with a simulated Apple credential.

## Acceptance

- Keep the system sign-in sheet and existing retry action. One tap should start one request, and dismissing the sheet should return to a retryable idle state.
- Compare first sign-in, returning sign-in, interruption, cancellation and retry, and account-deletion reauthentication with a dedicated test identity.
- Preserve the existing Apple consent scopes and Firebase credential verification. Diagnostics should retain only allowlisted phase and result categories.
