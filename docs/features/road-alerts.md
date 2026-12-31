# Road alerts on Android and iOS

The foreground map and turn-by-turn guidance share one upper-left sign. The sign follows day/night mode, shows distance and the reported road number when available, and counts down for 15 seconds. The driver can dismiss it immediately.

| Map layer | Eligible items |
| --- | --- |
| Traffic alerts | Accidents, closures, hazards, roadworks and police from the visible incident feed, plus live police pins |
| Speed cameras | Fixed speed cameras, independently of Traffic alerts |
| All other layers | None, including road condition cameras and traffic video |

The incident age filter applies. Skip the driver's own reports and cleared incidents. Merge police markers using the map's coincidence rule. A known camera bearing must face approaching traffic.

## Timing

Evaluate current data once per second while visible. Require a recent fix (up to 10 seconds old), accuracy within 35 m, a heading and speed of at least 2 m/s. Look ahead 45 seconds at current speed, bounded to 150–2,000 m. A new matching report can qualify as soon as the refreshed feed includes it.

During guidance measure along the forward route from the nearest aligned segment and allow 22 m of lateral separation. Without guidance use the heading and a 12–32 m corridor. Free driving cannot reliably distinguish adjacent roads or predict bends. Feed refresh and GPS quality affect lead time.

Prefer accidents and closures, then hazards, roadworks, police and cameras. Break ties by distance. A higher priority alert can replace the current one. Recheck remaining candidates as the car moves. Drop passed or invalid items. Save hashed identifiers per account and a last movement timestamp locally. After 30 minutes without observed movement a new drive can warn again.

## Show place

Recheck the live source and layer on tap. On the main map center and open the matching report, police pin or camera details. During guidance show a separate pinned preview for six seconds, with an immediate close action. Keep the route and destination intact. Never open external directions automatically.

## Verification

Run the Android RoadAlertsTest and RoadAlertHostTest, iOS IncidentMapTests and RoadCameraTests, and the iOS shell UI test for Show place. For a field check use a passenger or a simulator. Compare both themes, drive past a report, turn back briefly, add another report inside the approach corridor, and repeat with each layer disabled. Verify that guidance continues after closing the preview.
