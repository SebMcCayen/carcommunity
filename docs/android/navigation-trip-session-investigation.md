# Android navigation session crash

Tracks [#1475](https://github.com/SebMcCayen/carcommunity/issues/1475). The report records a fatal `SecurityException` on Android 1.1.22 (target SDK 36) in Mapbox's `NavigationNotificationService.notificationDataObserver`. The available excerpt stops before Android's complete eligibility message.

## Starting point

- The application declares the location foreground-service permission. That declaration alone does not establish that a while-in-use location grant was usable at service promotion.
- The Mapbox observer starts the trip session on attachment. Check the activity lifecycle and a fresh permission result at that boundary, and distinguish starting a session from continuing existing turn-by-turn guidance.
- Review the full Crashlytics event in Firebase, including affected builds and device/OS distribution, before attributing the incident to a permission change or an app transition.

## Acceptance

- Start guidance, background and return to it, and verify voice, route, and notification continuity.
- Exercise the permission prompt, denial, approximate-only location, and app switching during startup on API 34+.
- Check that returning to an eligible screen allows a safe start and one active session. Use the existing permission affordance when a grant is missing.
- Keep the permission surface unchanged. Validate with the Mapbox-enabled build and keep crash evidence within authorized diagnostics.
