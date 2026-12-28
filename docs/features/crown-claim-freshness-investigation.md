# Crown Hunt claim freshness

Tracks [#1461](https://github.com/SebMcCayen/carcommunity/issues/1461). An aggregate check of the matching detection window traced the episode to auto-spawned crowns. The data does not record app version or platform.

## Starting point

- Google Play serves Android 1.1.22. The build source lacks the one-shot recovery for auto-spawned crowns merged in [#1431](https://github.com/SebMcCayen/carcommunity/pull/1431). The current main branch contains that recovery.
- Verify that the existing recovery covers the production symptom before changing the claim flow. It checks for a newer fix when the stale response arrives. A later fix can fall outside that automatic attempt, so the sheet's manual recovery matters.
- The reported distance bucket describes the episode. Freshness validation occurs before the distance check on a stale attempt.
- Hand-placed points use a separate path. A stale result there is shown as a terminal outcome, so in-sheet retry is a separate improvement from validating the auto-spawn fix.

## Acceptance

- Exercise fresh, stale, unavailable, and late-arriving GPS fixes in the selected crown sheet. Keep feedback in the sheet and let the user recover without repeated taps.
- Preserve server validation of position age, geofence, and movement.
- A retry after a confirmed stale rejection needs a real newer fix. An uncertain transport result must retain its original idempotency key.
- Verify that dismissing the sheet or switching crowns cannot submit an unexpected claim or duplicate an award.
