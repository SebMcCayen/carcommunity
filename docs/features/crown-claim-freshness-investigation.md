# Crown Hunt claim freshness

Tracks [#1461](https://github.com/SebMcCayen/carcommunity/issues/1461). The detector recorded one episode ending without a successful claim. It groups freshness outcomes across auto-spawned and hand-placed crowns and does not report platform, app version, or claim flow.

## Starting point

- Google Play serves Android 1.1.22. The build source lacks the one-shot recovery for auto-spawned crowns merged in [#1431](https://github.com/SebMcCayen/carcommunity/pull/1431). The current main branch contains that recovery.
- Hand-placed points use a separate path. Follow both clients from the selected crown to GPS acquisition, submission, and retry messaging to establish which recovery behavior is available.
- The issue's coarse distance bucket describes the episode, so it cannot establish that the stale attempt passed or failed the geofence.

## Acceptance

- Check fresh, stale, unavailable, and late-arriving GPS fixes in the selected crown sheet. Keep feedback in the sheet and allow the user to recover without repeated taps.
- Preserve server validation of position age, geofence, and movement.
- A retry after a confirmed stale rejection needs a real newer fix. An uncertain transport result must retain its original idempotency key.
- Verify that dismissing the sheet or switching crowns cannot submit an unexpected claim or duplicate an award.
