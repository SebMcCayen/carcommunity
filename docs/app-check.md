# App Check — registration and production enforcement plan (Phase 15)

## Current state

| Surface   | Provider                                             | Status                                                                                                                                 |
| --------- | ---------------------------------------------------- | -------------------------------------------------------------------------------------------------------------------------------------- |
| Functions | built-in v2 enforcement | Every callable sets `enforceAppCheck: process.env.FUNCTIONS_EMULATOR !== 'true'` (guard test: `functions/src/__tests__/appcheck-guard.test.ts`) |
| Android  | Play Integrity (release) / debug provider (debug builds) | Registered in `KccApplication`; no-op until `google-services.json` is provisioned. Debug builds can pin a stable debug secret — see below |
| Admin web | reCAPTCHA Enterprise   | Registered in `apps/admin/src/lib/firebase.ts`; no-op until `VITE_APPCHECK_SITE_KEY` is configured |
| iOS      | App Attest with DeviceCheck fallback (release) / debug provider (debug builds) | Configured in `FirebaseBootstrap` before Firebase startup; skipped when `GoogleService-Info.plist` is absent. Production registration requires the iOS production cutover |

Emulator/CI: the Functions emulator runs with enforcement DISABLED (the
`FUNCTIONS_EMULATOR` guard); clients use debug providers
(`VITE_APPCHECK_DEBUG_TOKEN` on web, `DebugAppCheckProviderFactory` on
Android debug builds, and `AppCheckDebugProviderFactory` on iOS debug builds).
Config-less iOS validation builds skip Firebase and App Check initialization
entirely.

## Android nearby map reads

The [Android Functions client](https://github.com/firebase/firebase-android-sdk/blob/main/firebase-functions/src/main/java/com/google/firebase/functions/FirebaseContextProvider.kt)
can send a placeholder when its App Check provider fails. That can result in
repeated invalid-token responses even with a valid Auth session. A verification
failure alone does not identify a device or the reason Play Integrity failed.

Before polling live drivers, incidents or police reports, the Android client
uses [getAppCheckToken(false)](https://firebase.google.com/docs/reference/android/com/google/firebase/appcheck/FirebaseAppCheck)
on the default Firebase app. The SDK owns the token and refreshes it as
needed. The three reads share one readiness check at a time. If it fails or
times out after 10 seconds, skip the read and defer further attempts for
10, 20, 40, then at most 60 seconds. A successful check resets the delay.
The next poll uses the current map center. No old read is replayed. A failed
poll follows the existing failure path and never substitutes an empty list.

This guard covers the Android provider failure path only. iOS keeps its
existing App Attest / DeviceCheck setup. Server enforcement, authentication,
live publication, hide/stop controls and other writes remain unchanged.

On a Play-installed build, verify a cold map open and recovery after a
temporary connection loss across all three layers. Compare invalid App Check
responses with successful reads and Play Integrity exchanges. Fewer rejections
alone cannot establish that the map recovered. Never log tokens or positions.

## Android debug builds — stable debug token (one-time setup)

**Symptom this solves:** after every debug rebuild/reinstall, App-Check-gated
callables (`feedback-reportIssue` — "report an issue" — and every other
`onCall`) start failing with `UNAUTHENTICATED` until a new debug token is
registered by hand.

**Cause:** `DebugAppCheckProviderFactory` generates its secret with
`UUID.randomUUID()` on first run and stores it in SharedPreferences inside the
app's data dir. An uninstall/reinstall wipes it, so the next launch mints a new,
*unregistered* secret. (The Android SDK has no `FIREBASE_APP_CHECK_DEBUG_TOKEN`
environment variable — that mechanism is web/JS only.)

**Fix:** pick one UUID, pin it locally, register it once.

1. Generate a UUID: `uuidgen` (or any v4 UUID).
2. Add it to `apps/android/local.properties` — gitignored, so the value is
   never committed (this repo is public):

   ```properties
   appcheck.debugToken=<your-uuid>
   ```

3. Register the same UUID once in the Firebase console → **App Check** →
   the Android app → **⋮ → Manage debug tokens** → **Add debug token**.
4. Rebuild. `app/build.gradle.kts` exposes the value as
   `BuildConfig.APP_CHECK_DEBUG_TOKEN` (debug build type only), and
   `AppCheckDebugSecret.seedIfConfigured` writes it into the SDK's debug store
   (`com.google.firebase.appcheck.debug.store.<persistenceKey>` /
   `com.google.firebase.appcheck.debug.DEBUG_SECRET`, verified against
   `firebase-appcheck-debug` 19.3.0) **before** the provider factory is
   installed. From then on every rebuild reuses the registered token.

Leaving `appcheck.debugToken` unset is fully supported and is the default: CI
and fresh clones build green and keep the old SDK-generated-token behaviour.
Release builds are untouched — they attest with Play Integrity, and the
`BuildConfig` field is hard-coded empty outside the debug build type.

Treat the token like a credential: anyone holding it can pass App Check as this
app. Rotate by registering a new UUID and deleting the old one in the console.

**Not this bug — and check it FIRST:** a missing `allUsers → roles/run.invoker`
binding on the Cloud Run service backing a **v2 callable** (`onCall`) produces
the *same* `UNAUTHENTICATED` the app sees for a rejected App Check token, on
**debug builds too** — not only release builds, as this section previously
claimed. That wording sent one investigation down the wrong path for weeks.

Tell them apart from the server, not by guessing:

```sh
firebase functions:log --only <group>-<fn> --project <project-id>
```

* **No invocations at all**, only lines like `The request was not authorized to
  invoke this service. The access token could not be verified.` → the request
  died at the Cloud Run edge. The function never ran, so App Check is not even
  reached. This is the IAM problem, and it is a gcloud/console action, not a
  client change.
* **Invocations appear** and are rejected → the function ran; now App Check (or
  sign-in) is a live candidate.

The trap that makes this persist: `firebase-tools` applies the invoker binding
for a callable **only when the function is first CREATED**
(`Fabricator.createV2Function` has an `isCallableTriggered` branch calling
`setInvokerCreate`; `updateV2Function` has **no** such branch). So if the very
first deploy of a callable failed at the set-invoker step — e.g. the deploy
service account did not yet hold `roles/run.admin` — the Cloud Function object
still exists, every later deploy takes the *update* path, and the binding is
**never** applied. Re-deploying does not fix it and never will; the binding must
be set once by hand:

```sh
gcloud run services add-iam-policy-binding <service> \
  --region=europe-west1 --member=allUsers --role=roles/run.invoker \
  --project=<project-id>
```

(The Cloud Run service name is the function name **lower-cased**, e.g.
`feedback-reportIssue` → `feedback-reportissue`.)

The Android client now names the cause for you: `FeedbackFailureDiagnosis`
splits `UNAUTHENTICATED` into `SERVICE_NOT_INVOCABLE` (edge rejection),
`APP_CHECK_REJECTED` and `SIGNED_OUT`, and logs the matching remediation to
logcat under the `FeedbackRepository` tag.

Granting `allUsers` invoker sounds alarming but is the intended setup for v2
callables specifically: it only lets a request *reach* the service, where the
function's own Firebase Auth check and `enforceAppCheck` are what actually
authorize it — an unauthenticated or unattested caller is rejected before the
function does any work. Apply it **only** to a service you have confirmed is an
`onCall` callable with both of those in place. Adding it to a plain `onRequest`
HTTP function that relies on IAM for its gating would expose that endpoint to
the public internet.

## Production rollout (at cutover, per the migration plan)

1. Provision providers in the Firebase console: Play Integrity for the
   Android app id, App Attest and DeviceCheck for the iOS app id, and reCAPTCHA
   Enterprise for the admin hosting domain. Configure `VITE_APPCHECK_SITE_KEY`
   in the admin build environment.
2. **Monitor-only window (min. 1 week):** keep console enforcement OFF for
   Firestore/RTDB/Storage and rely on the callables' built-in enforcement
   being observable in Cloud Monitoring (`verified` vs `unverified`
   request metrics). Register debug tokens for CI.
3. **Enforcement criteria** (all must hold before flipping console
   enforcement ON for Firestore/RTDB/Storage):
   - ≥ 99% of production requests carry valid App Check tokens over 7 days;
   - zero unexplained `unverified` spikes;
   - a tested rollback: enforcement OFF is a console switch, no deploy.
4. Flip enforcement per product: Firestore → RTDB → Storage, one at a
   time, watching error rates between steps.

## Rollback

Disable enforcement in the Firebase console (no code change, immediate).
Client-side registration stays in place — it is harmless without
enforcement.
