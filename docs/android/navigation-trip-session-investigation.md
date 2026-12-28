# Android navigation session crash

Tracks [#1475](https://github.com/SebMcCayen/carcommunity/issues/1475). The report records a fatal `SecurityException` on Android 1.1.22 (target SDK 36) in Mapbox's `NavigationNotificationService.notificationDataObserver`. The available excerpt stops before Android's complete eligibility message.

## Starting point

- The application declares the location foreground-service permission. That declaration alone does not establish that a while-in-use location grant was usable at service promotion.
- The app starts the trip session from the Mapbox attachment observer. The attached activity can still be below `RESUMED`, and the permission snapshot is remembered across resume. Mapbox 3.26.0 [promotes the service in its notification callback](https://github.com/mapbox/mapbox-navigation-android/blob/v3.26.0/navigation/src/main/java/com/mapbox/navigation/core/trip/service/NavigationNotificationService.kt#L21-L47) and rethrows `SecurityException`. A catch around the app call cannot cover the asynchronous callback.
- Evaluate deferring only the initial start until the activity is resumed and the current fine-location permission is granted. Keep an established session running through Home and lock transitions. Validate the pause-between-start-and-promotion race before adopting this approach.
- Review the full Crashlytics event in Firebase, including affected builds and device/OS distribution, before attributing the incident to a permission change or an app transition.

## Acceptance

- Start guidance, background and return to it, and verify turn instructions, route progress, GPS, and the trip notification.
- Exercise the permission prompt, denial, approximate-only location, and app switching during startup on API 34+.
- Check that returning to an eligible screen allows a safe start and one active session. Use the existing permission affordance when a grant is missing.
- Keep the permission surface unchanged. Validate with the Mapbox-enabled build and keep crash evidence within authorized diagnostics.
