/**
 * applyEntitlement — the single writer for subscription entitlement state
 * (Phase 11). Not a callable.
 *
 * Applies one verified (or manually granted) entitlement outcome
 * atomically-in-order across the three places it lives:
 * subscriptions/{uid} (the record), users/{uid}.activeMember (rules
 * read this via isActiveMember), and the activeMember custom claim
 * (RTDB rules read this for live-location markers).
 *
 * Fail-safe ordering via applyPrivilegeChange (Phase 8): granting
 * entitlement INCREASES privilege → records commit before the claim;
 * revoking DECREASES it → the claim is cleared and refresh tokens are
 * revoked before the records. Rechecks of already-inactive accounts keep
 * their sessions. A partial failure never leaves someone
 * with more access than their records say.
 */

import { FieldValue } from 'firebase-admin/firestore';
import { adminAuth, db } from '../firebase';
import { applyPrivilegeChange, computeUpdatedClaims } from '../admin/claims-core';
import { plusBadgeEligible, supporterBadgeEligible } from './supporter-badge-core';
import { membershipMapRingProjection } from './map-ring-core';
import {
  reserveAppleReconciliation,
  releasePurchaseVerification,
} from './purchase-token-ownership';
import type { AppleEventVersion } from './apple-state-core';
import {
  buildSubscriptionDocument,
  grantsLegacyActiveMember,
  type EntitlementRecordInput,
} from './subscription-core';

export interface ApplyEntitlementOptions {
  /** Internal lease already held by the verified Apple purchase/notification. */
  appleReservation?: string;
  /** Optional audit event committed atomically with the Firestore entitlement records. */
  auditEvent?: Record<string, unknown>;
  /** Committed with the records, so retries never advance ahead of an applied Apple state. */
  appleEvent?: { purchaseTokenHash: string; version: AppleEventVersion };
}

export async function applyEntitlement(
  input: EntitlementRecordInput,
  options: ApplyEntitlementOptions = {},
): Promise<void> {
  if (input.platform === 'apple' && !options.appleReservation) {
    const reservation = await reserveAppleReconciliation(input, new Date());
    try {
      await applyEntitlement(input, { ...options, appleReservation: reservation });
    } finally {
      await releasePurchaseVerification(input.userId, input.purchaseTokenHash!, reservation);
    }
    return;
  }
  const active = grantsLegacyActiveMember(input);
  const targetUser = await adminAuth.getUser(input.userId);
  const userRef = db.collection('users').doc(input.userId);
  const lifecycleRef = db.collection('userLifecycle').doc(input.userId);
  let revokeSession = false;
  let revocationPending = false;
  if (!active) {
    const [user, lifecycle] = await Promise.all([userRef.get(), lifecycleRef.get()]);
    const hadMemberFlag = user.get('activeMember') === true;
    const hadMemberClaim = targetUser.customClaims?.activeMember === true;
    revocationPending = lifecycle.get('subscriptionTokenRevocationPending') === true;
    revokeSession = hadMemberFlag || hadMemberClaim || revocationPending;

    // The member flag remains set until the records commit. If only the claim
    // grants access, record the downgrade before clearing it so a failed Auth
    // revocation can still be retried after the claim is gone.
    if (hadMemberClaim && !hadMemberFlag && !revocationPending) {
      await lifecycleRef.set({ subscriptionTokenRevocationPending: true }, { merge: true });
      revocationPending = true;
    }
  }

  await applyPrivilegeChange({
    decreasesPrivilege: !active,
    writeClaims: async () => {
      await adminAuth.setCustomUserClaims(
        input.userId,
        computeUpdatedClaims(targetUser.customClaims, { activeMember: active }),
      );
      if (revokeSession) {
        await adminAuth.revokeRefreshTokens(input.userId);
      }
    },
    commitRecords: async () => {
      const ring = membershipMapRingProjection(input, new Date(), input.userId);
      const batch = db.batch();
      batch.set(db.collection('subscriptions').doc(input.userId), {
        ...buildSubscriptionDocument(input, () => FieldValue.serverTimestamp()),
        ...(ring.refreshAt ? { mapRingRefreshAt: ring.refreshAt } : {}),
      });
      batch.set(
        userRef,
        {
          activeMember: active,
          supporterBadgeEligible: supporterBadgeEligible(input, new Date()),
          plusBadgeEligible: plusBadgeEligible(input, new Date()),
          membershipMapRingEligible: ring.membershipMapRingEligible,
          updatedAt: FieldValue.serverTimestamp(),
        },
        { merge: true },
      );
      if (revocationPending) {
        batch.set(
          lifecycleRef,
          { subscriptionTokenRevocationPending: FieldValue.delete() },
          { merge: true },
        );
      }
      if (options.auditEvent) {
        batch.set(db.collection('adminAuditEvents').doc(), options.auditEvent);
      }
      if (options.appleEvent) {
        batch.set(
          db.collection('subscriptionAppleEvents').doc(options.appleEvent.purchaseTokenHash),
          {
            ...options.appleEvent.version,
            uid: input.userId,
            updatedAt: FieldValue.serverTimestamp(),
          },
        );
      }
      await batch.commit();
    },
  });
}
