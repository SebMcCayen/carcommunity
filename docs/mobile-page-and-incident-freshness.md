# Opening pages and keeping road alerts current

## Mobile data lifetime

The authenticated shell owns reusable page data. Changing the account creates a new shell. Use existing Firestore and image caches for on-device persistence. Do not copy private callable payloads, download URLs, routes or coordinates into a second disk cache. A new install, an expired preview and a protected screen can all need a fresh response.

| Surface | Display on entry | Refresh and invalidation |
| --- | --- | --- |
| Events | Existing teaser stream and selected summary | Reconnect in the background. A brief network failure can show recent rows with retry. Clear on denial. Details and actions still need their own checks. |
| Partners and clubs | Company cards or public directory, up to five minutes | Fetch access, private membership, invites and codes separately. Leave the feature flag in the shell. |
| Garage, points, leaderboards and Crown Hunt | Reuse available snapshots, scope and filters | Suspend page listeners when unused. A visible map may still need data. Recheck subscription and action permissions. |
| Drive history | Community first page for up to 30 seconds in the same session | Drop after deletion. Paid history, stats and route access need a fresh check. |
| Friend graph | Share one request, reuse successes for 15 seconds | Invalidate on graph edits. Fence late responses. No hidden read receipt or chat read. |
| Member profile | Header once block and public reads permit | Load secondary sections independently. Unknown balances stay unknown. |
| Chats, support, moderation, membership, position | Page controls and reserved space during initial reads | Keep server and feature gates. No speculative fetch of protected content. |

This change introduces no general background page refresh job. Full list fallbacks are deliberately limited to errors the client can identify as transient. An unknown error must not be interpreted as permission.

## Traffic

A server write to `mapSignals/incidents` carries only `changedAt`. User reports, removals and votes update this document atomically with the mutation. Active maps subscribe when traffic alerts are on. The first signal requests a nearby refresh immediately. Coalesce bursts over two seconds and retain the existing 15-second sweep for recovery. A server snapshot at connection can also trigger a refresh. The existing authenticated, geo-bounded callable, age preferences, expiry checks, viewport and result cap still apply. The separate police proximity feed retains its own behavior.

The same scheduler now runs every minute. At minutes 00 and 30 it reconciles the national feed. Other ticks query Situation.ModifiedTime over the last three minutes and compare only returned incident IDs. Empty changes are normal. A delta cannot delete absent incidents or extend national freshness. Discard a delta at 500 situations or over 1,000 deviations and investigate repeated warnings. Vanished items may remain until full reconciliation. Upstream publishing, scheduler delays, retries, disconnection and map filtering preclude a zero-delay guarantee.

## Acceptance and rollout

1. Compare the same Android and iPhone builds against main with identical test accounts, network conditions and datasets. Record cold launch, warm return and process restart separately. For at least 100 warm opens per target, measure tap to first usable data and tap to fresh data via frame timestamps. Report p50 and p95. The warm target is p95 at most 100 ms. Exclude titles and placeholders as useful data. Confirm map startup, scroll, tabs and focus remain stable.
2. Exercise slow and disconnected networks, sign-out during a request, a different account on the same device, blocks, revoked club access, subscription downgrade, drive deletion and expired offers. Check that opening another page produces no read receipt. Inspect active subscriptions after leaving each page.
3. Deploy reviewed rules and functions together before distributing clients. Check that a full sync has established fresh metadata. On two internal devices with the same viewport, report a test hazard in a test environment, then confirm and clear it. Record write acknowledgment to visible marker. Test bursts, disabled layers, navigation, reconnect, an older delayed response and the 15-second fallback. Replay a synthetic changed accident between full syncs. Never submit fake hazards to production.
4. Compare daily invocations, duration, Firestore reads/writes, egress and rate-limit errors with the prior week, normalized by active map minutes. The schedule changes from 48 to 1,440 daily invocations, with the same 48 full runs. Each changed batch or committed mutation can wake every active map nationwide. Measure nearby reads per wakeup, including reads for rules. No fixed savings estimate is assumed.
5. For rollback, restore the previous scheduler and writers. Old clients ignore signals and new clients retain polling without new signals. Keep national freshness metadata and full reconciliation intact.
