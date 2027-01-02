# Road alerts on Android and iOS

The foreground map and turn-by-turn guidance share one upper-left sign. The sign follows day/night mode, shows distance and the reported road number when available, and counts down for up to 20 seconds. The driver can dismiss it immediately.

| Map layer | Eligible items |
| --- | --- |
| Traffic alerts | Accidents, closures, hazards, roadworks and police from the visible incident feed, plus live police pins |
| Speed cameras | Fixed speed cameras, independently of Traffic alerts |
| All other layers | None, including road condition cameras and traffic video |

The incident age filter applies. Skip the driver's own reports and cleared incidents. Merge police markers using the map's coincidence rule. A known camera bearing must face approaching traffic.

## Road matching

Evaluate current reports every second in the foreground. Require a recent fix (up to 10 seconds old), accuracy within 20 m, heading and speed of 2–100 m/s. Multiply current speed by the lead time below and clamp the resulting distance along the road to 150–3,000 m. These are eligibility thresholds, before any delay for data, positioning or other warnings.

| Report | Lead time | At 90 km/h | At 120 km/h | Solo display |
| --- | ---: | ---: | ---: | ---: |
| Accident or road closure | 90 s | 2,250 m | 3,000 m | 20 s |
| Roadwork | 75 s | 1,875 m | 2,500 m | 15 s |
| Hazard | 60 s | 1,500 m | 2,000 m | 15 s |
| Police or fixed speed camera | 45 s | 1,125 m | 1,500 m | 15 s |

Use at least 3,600 m for feed queries so the vehicle can travel 500 m at 120 km/h between 15-second polls and still have data for the full warning distance. A newly reported incident inside the window can qualify on the next evaluation. Slowing down alone does not cut short an active sign while the road still matches.

Both clients use the [Mapbox Streets v8 road layer](https://docs.mapbox.com/data/tilesets/reference/mapbox-streets-v8/#road) from [vector tiles](https://docs.mapbox.com/api/maps/vector-tiles/). Fetch zoom 14 tiles only for nearby candidates using the existing public map token. The tile indices disclose approximate areas to Mapbox. No driver trace, report payload or account ID is sent with the tile request. These API requests can incur additional usage. Limit concurrent requests to three, retain up to 16 decoded tiles in foreground memory for 15 minutes, and back off for 30 seconds after failure.

- Match the car using position, accuracy, heading and permitted travel direction. Independently snap each event to the nearest plausible road within 12 m. Reject conflicting road numbers, wrong-facing cameras and ambiguous crossings, including competing bridge or tunnel levels.
- During guidance, compare the snapped points with the remaining forward route and measure along its geometry. A separate carriageway closer to the route takes precedence over a nearby marker.
- During free driving, follow connected road vertices, favoring a consistent road number, name, class and heading. Stop on ambiguous forks. Do not predict a turn onto a ramp. Measure distance along the predicted path.
- With no usable geometry, skip the alert. The initial fetch and feed refresh can reduce lead time. A map centreline cannot establish every lane or traffic restriction, and a free-drive prediction cannot know a driver's future turn. ETA uses current speed.

## Simultaneous reports

Re-evaluate upcoming unshown reports at each tick. Display one sign with a +N count of other eligible reports. Discard passed, removed or newly disabled items. Within ten seconds of passing a report, use earliest ETA first. For later reports give accidents and closures a nine-second advantage, hazards six and roadworks three over police and cameras. Break ties by severity, distance and ID. A newly arriving accident or closure can immediately interrupt a lower severity sign.

Show a single accident or closure for up to 20 seconds and any other single warning for up to 15 seconds. With one waiting use 5–8 seconds so the next sign has five seconds of lead time when possible. With multiple waiting use five seconds. Never extend a shortened sign. Dismissing a sign frees its slot on the next evaluation. A displayed or interrupted sign counts as seen. Very dense groups can still be passed before every item is shown.

At 90 km/h with simultaneous reports 200 m, 500 m and 900 m ahead, the police sign appears first (+2), then the camera after five seconds (+1), then the accident after another eight seconds. Save hashed identifiers per account and a last movement timestamp locally. After 30 minutes without observed movement a new drive can warn again.

## Show place

Recheck the live source and layer on tap. On the main map center and open the matching report, police pin or camera details. During guidance show a separate pinned preview for six seconds, with an immediate close action. Keep the route and destination intact. Never open external directions automatically.

## Verification

Run the Android RoadAlertsTest and RoadAlertHostTest, iOS IncidentMapTests and RoadCameraTests, and the iOS shell UI test for Show place. For a field check use a passenger or a simulator. Compare both themes, drive past a report, turn back briefly, add another report inside the approach corridor, and repeat with each layer disabled. Verify that guidance continues after closing the preview.
