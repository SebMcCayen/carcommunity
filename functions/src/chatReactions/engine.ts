import { randomUUID } from 'node:crypto';
import {
  FieldValue,
  Timestamp,
  type Firestore,
  type Transaction,
  type DocumentSnapshot,
} from 'firebase-admin/firestore';
import { HttpsError } from 'firebase-functions/v2/https';
import {
  digest,
  messagePath,
  nextCounts,
  unavailable,
  type ReactionInput,
  type ReactionListInput,
  type ReactionRoom,
  type ReactionState,
} from './core';

export type ReactionAuthority = (
  tx: Transaction,
  uid: string,
  room: ReactionRoom,
  adding: boolean,
) => Promise<void>;
const epoch = (doc: DocumentSnapshot): string => {
  const time = doc.get('createdAt');
  if (!(time instanceof Timestamp)) return unavailable();
  return `${time.seconds}:${time.nanoseconds}`;
};
export function visible(doc: DocumentSnapshot): boolean {
  const data = doc.data();
  return (
    !!data &&
    !['removed', 'hidden', 'auto_hidden'].includes(String(data.status)) &&
    !['removed', 'auto_hidden'].includes(String(data.moderationState)) &&
    (!(data.expireAt instanceof Timestamp) || data.expireAt.toMillis() > Date.now()) &&
    data.removed !== true &&
    data.hidden !== true &&
    data.deleted !== true &&
    (typeof data.text === 'string'
      ? data.text.trim().length > 0
      : typeof data.message === 'string' && data.message.trim().length > 0) &&
    (!(data.expiresAt instanceof Timestamp) || data.expiresAt.toMillis() > Date.now())
  );
}
export async function requireTarget(
  tx: Transaction,
  db: Firestore,
  uid: string,
  path: string,
): Promise<DocumentSnapshot> {
  const doc = await tx.get(db.doc(path));
  if (!visible(doc)) return unavailable();
  const author = doc.get('senderUid') ?? doc.get('authorUserId') ?? doc.get('authorUid');
  if (typeof author !== 'string' || !author) return unavailable();
  if (author !== uid) {
    const blocks = await tx.getAll(
      db.doc(`userBlocks/${uid}/blocked/${author}`),
      db.doc(`userBlocks/${author}/blocked/${uid}`),
    );
    if (blocks.some((block) => block.exists)) return unavailable();
  }
  return doc;
}
function state(doc: DocumentSnapshot, parentEpoch: string): ReactionState {
  if (!doc.exists || doc.get('parentEpoch') !== parentEpoch) return { emojiId: null, version: 0 };
  const version = doc.get('version'),
    emojiId = doc.get('emojiId');
  if (
    !Number.isSafeInteger(version) ||
    version < 0 ||
    !(emojiId === null || typeof emojiId === 'string')
  )
    throw new HttpsError('failed-precondition', 'Reaction state unavailable.');
  return { emojiId, version };
}
/** A shared request budget also bounds read/no-op/replay abuse; committed changes have their own limit. */
function budget(data: FirebaseFirestore.DocumentData | undefined, changing: boolean, now: number) {
  const windowStart = Number(data?.windowStart ?? 0);
  const old = now - windowStart < 60_000 && windowStart <= now ? data : undefined;
  const requests = Number(old?.requests ?? 0),
    changes = Number(old?.changes ?? 0);
  if (requests >= 120 || (changing && changes >= 20))
    throw new HttpsError('resource-exhausted', 'Try again later.', {
      retryAfterMs: Math.max(1000, 60_000 - (now - windowStart)),
    });
  return {
    windowStart: old ? windowStart : now,
    requests: requests + 1,
    changes: changes + Number(changing),
  };
}
// Two single-field range indexes keep both views bounded without scanning anonymous
// selections. Only a random suffix is sent to clients, never a private record ID.
function listPrefix(path: string, parentEpoch: string, emojiId?: string) {
  return digest(JSON.stringify([path, parentEpoch, emojiId ?? null])) + ':';
}

function listKeys(input: ReactionInput, path: string, parentEpoch: string) {
  if (!input.shareIdentity || !input.emojiId) return {};
  const key = randomUUID();
  return {
    messageListKey: listPrefix(path, parentEpoch) + key,
    emojiListKey: listPrefix(path, parentEpoch, input.emojiId) + key,
  };
}

export class MessageReactionEngine {
  constructor(
    private readonly db: Firestore,
    private readonly authorize: ReactionAuthority,
  ) {}
  async set(uid: string, input: ReactionInput) {
    const path = messagePath(input, input.messageId),
      record = this.db.doc(`chatMessageReactions/${digest(uid + '\0' + path)}`);
    const receipt = this.db.doc(`chatReactionOperations/${digest(uid + '\0' + input.operationId)}`);
    const fingerprint = digest(JSON.stringify(input));
    const outcome = await this.db.runTransaction(async (tx) => {
      await this.authorize(tx, uid, input, input.emojiId !== null);
      const guard = this.db.doc(`chatReactionRateLimits/${uid}`),
        rate = await tx.get(guard),
        now = Date.now(),
        requestBudget = budget(rate.data(), false, now);
      try {
        const parent = await requireTarget(tx, this.db, uid, path),
          parentEpoch = epoch(parent);
        const [own, previousOp] = await Promise.all([tx.get(record), tx.get(receipt)]);
        const current = state(own, parentEpoch);
        if (previousOp.exists && previousOp.get('fingerprint') !== fingerprint)
          throw new HttpsError('already-exists', 'Operation already used.');
        // Replay is authorized again, returns CURRENT state, and never reapplies old state.
        const duplicate = previousOp.exists;
        if (!duplicate && current.version !== input.expectedVersion)
          throw new HttpsError('aborted', 'Reaction changed. Refresh before retrying.');
        const changed = !duplicate && current.emojiId !== input.emojiId;
        const nextBudget = changed ? budget(rate.data(), true, now) : requestBudget;
        const result = changed ? { emojiId: input.emojiId, version: current.version + 1 } : current;
        const counts = changed
          ? nextCounts(parent.get('reactionCounts'), current.emojiId, input.emojiId)
          : (parent.get('reactionCounts') ?? {});
        // All domain validation is complete before staging any reaction or receipt writes.
        tx.set(guard, { ...nextBudget, expireAt: Timestamp.fromMillis(now + 120_000) });
        if (changed) {
          tx.set(record, {
            uid,
            parentPath: path,
            parentEpoch,
            roomKey: `${input.scope}:${input.roomId}`,
            ...result,
            ...listKeys(input, path, parentEpoch),
            updatedAt: FieldValue.serverTimestamp(),
          });
          tx.update(parent.ref, { reactionCounts: counts, reactionCatalogVersion: '18.0' });
        }
        if (!duplicate)
          tx.create(receipt, {
            uid,
            fingerprint,
            parentPath: path,
            createdAt: FieldValue.serverTimestamp(),
            expireAt: Timestamp.fromMillis(now + 7 * 86400_000),
          });
        return { value: { messageId: input.messageId, ...result, counts } };
      } catch (error) {
        if (!(error instanceof HttpsError)) throw error;
        // Return domain errors until commit so failed targets/versions still spend one request.
        tx.set(guard, { ...requestBudget, expireAt: Timestamp.fromMillis(now + 120_000) });
        return { error };
      }
    });
    if (outcome.error) throw outcome.error;
    return outcome.value!;
  }
  async list(uid: string, input: ReactionListInput) {
    const path = messagePath(input, input.messageId);
    const outcome = await this.db.runTransaction(async (tx) => {
      await this.authorize(tx, uid, input, false);
      const guard = this.db.doc(`chatReactionRateLimits/${uid}`);
      const rate = await tx.get(guard);
      const now = Date.now();
      const next = budget(rate.data(), false, now);
      const charge = () =>
        tx.set(guard, { ...next, expireAt: Timestamp.fromMillis(now + 120_000) });
      try {
        const parentEpoch = epoch(await requireTarget(tx, this.db, uid, path));
        const field = input.emojiId ? 'emojiListKey' : 'messageListKey';
        const prefix = listPrefix(path, parentEpoch, input.emojiId);
        const pageSize = 20;
        const page = await tx.get(
          this.db
            .collection('chatMessageReactions')
            .orderBy(field)
            .startAfter(prefix + (input.cursor ?? ''))
            .endBefore(prefix + 'g')
            .limit(pageSize + 1),
        );
        const rows = page.docs.slice(0, pageSize);
        const profiles = await Promise.all(
          rows.map(async (row) => {
            const reactor = row.get('uid');
            const emojiId = row.get('emojiId');
            if (
              typeof reactor !== 'string' ||
              !reactor ||
              reactor.includes('/') ||
              row.get('parentEpoch') !== parentEpoch ||
              row.get('parentPath') !== path ||
              typeof emojiId !== 'string' ||
              !emojiId ||
              (input.emojiId && emojiId !== input.emojiId)
            )
              return null;
            const [user, ...blocks] = await tx.getAll(
              this.db.doc(`users/${reactor}`),
              ...(reactor === uid
                ? []
                : [
                    this.db.doc(`userBlocks/${uid}/blocked/${reactor}`),
                    this.db.doc(`userBlocks/${reactor}/blocked/${uid}`),
                  ]),
            );
            const profile = user?.data();
            if (
              !profile ||
              blocks.some((edge) => edge.exists) ||
              profile.deleted ||
              profile.suspended ||
              profile.banned ||
              ['deleted', 'suspended', 'deletionPending', 'banned'].includes(profile.status)
            )
              return null;
            const avatar = profile.avatarPath;
            const avatarPath =
              typeof avatar === 'string' &&
              avatar.length <= 500 &&
              avatar.startsWith(`profileImages/${reactor}/`) &&
              /^[a-zA-Z0-9_-][a-zA-Z0-9_.-]*$/.test(avatar.split('/').slice(2).join('/'))
                ? avatar
                : null;
            const displayName =
              typeof profile.displayName === 'string'
                ? profile.displayName.trim().slice(0, 100)
                : null;
            return { emojiId, mine: reactor === uid, displayName, avatarPath };
          }),
        );
        const cursor =
          page.size > pageSize ? String(rows[pageSize - 1]!.get(field)).slice(prefix.length) : null;
        charge();
        return { value: { items: profiles.filter((item) => item !== null), cursor } };
      } catch (error) {
        if (!(error instanceof HttpsError)) throw error;
        charge();
        return { error };
      }
    });
    if (outcome.error) throw outcome.error;
    return outcome.value!;
  }

  async getMine(uid: string, room: ReactionRoom, messageIds: string[]) {
    const outcome = await this.db.runTransaction(async (tx) => {
      await this.authorize(tx, uid, room, false);
      // Reject an exhausted account before the bounded, but more expensive, parent fanout.
      const guard = this.db.doc(`chatReactionRateLimits/${uid}`),
        rate = await tx.get(guard),
        now = Date.now(),
        nextBudget = budget(rate.data(), false, now);
      try {
        const items = [];
        for (const messageId of [...new Set(messageIds)]) {
          const path = messagePath(room, messageId);
          let parent: DocumentSnapshot;
          let parentEpoch: string;
          try {
            parent = await requireTarget(tx, this.db, uid, path);
            parentEpoch = epoch(parent);
          } catch (error) {
            // Absence, expiry, moderation and blocks are equally unavailable. Never expose own state.
            if (error instanceof HttpsError && error.code === 'not-found') continue;
            throw error;
          }
          const own = await tx.get(
            this.db.doc(`chatMessageReactions/${digest(uid + '\0' + path)}`),
          );
          items.push({ messageId, ...state(own, parentEpoch) });
        }
        tx.set(guard, { ...nextBudget, expireAt: Timestamp.fromMillis(now + 120_000) });
        return { value: { items } };
      } catch (error) {
        if (!(error instanceof HttpsError)) throw error;
        tx.set(guard, { ...nextBudget, expireAt: Timestamp.fromMillis(now + 120_000) });
        return { error };
      }
    });
    if (outcome.error) throw outcome.error;
    return outcome.value!;
  }
}

/** Erasure is paged, idempotent, and never recreates missing parents. Call after account revocation. */
export async function eraseReactionRecord(
  db: Firestore,
  recordPath: string,
  expectedEpoch?: string,
): Promise<void> {
  await db.runTransaction(async (tx) => {
    const own = await tx.get(db.doc(recordPath));
    if (!own.exists || (expectedEpoch !== undefined && own.get('parentEpoch') !== expectedEpoch))
      return;
    const path = own.get('parentPath');
    if (
      typeof path !== 'string' ||
      !/^(communityChat|convoyChats|conversations|events|driverClubs)\/[^/]+\/messages\/[^/]+$/.test(
        path,
      )
    )
      throw new Error('Invalid reaction parent.');
    const parent = await tx.get(db.doc(path));
    if (parent.exists && epoch(parent) === own.get('parentEpoch') && own.get('emojiId'))
      tx.update(parent.ref, {
        reactionCounts: nextCounts(parent.get('reactionCounts'), own.get('emojiId'), null),
      });
    tx.delete(own.ref);
  });
}
export async function eraseUserReactions(db: Firestore, uid: string): Promise<void> {
  for (let pass = 0; ; pass++) {
    if (pass >= 20) throw new Error('Reaction erasure pending; retry.');
    const page = await db
      .collection('chatMessageReactions')
      .where('uid', '==', uid)
      .limit(50)
      .get();
    if (page.empty) break;
    for (const row of page.docs) await eraseReactionRecord(db, row.ref.path);
  }
  for (let pass = 0; ; pass++) {
    if (pass >= 20) throw new Error('Reaction receipt erasure pending; retry.');
    const page = await db
      .collection('chatReactionOperations')
      .where('uid', '==', uid)
      .limit(100)
      .get();
    if (page.empty) break;
    const batch = db.batch();
    page.docs.forEach((row) => batch.delete(row.ref));
    await batch.commit();
  }
}
