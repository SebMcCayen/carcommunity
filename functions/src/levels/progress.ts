import { Timestamp } from 'firebase-admin/firestore';
import { db } from '../firebase';
import { identityKeys, isCarCommunityRestricted } from '../access/carCommunity-core';
import { readCount, stockholmWeekKey } from '../points/points-economy-core';
import { levelForXp, MAX_XP, mergeLevelProgress, remainingAward, type LevelProgress } from './core';

export const LEVEL_LAUNCH_PATH = 'levelsConfig/launch';

export function activeLevelCutoff(
  launch: FirebaseFirestore.DocumentSnapshot,
  at: Date,
): Timestamp | null {
  const startsAt: unknown = launch.get('startsAt');
  return launch.get('active') === true && startsAt instanceof Timestamp &&
    at.getTime() >= startsAt.toMillis() ? startsAt : null;
}

async function canRecordProgress(tx: FirebaseFirestore.Transaction, uid: string): Promise<boolean> {
  const [policy, access] = await Promise.all([
    tx.get(db.doc('carCommunityPolicy/access')),
    tx.get(db.doc(`carCommunityAccess/${uid}`)),
  ]);
  if (policy.get('enforceInitialized') === false) return true;
  const data = access.data();
  const keys = identityKeys(data);
  const identities = keys.length
    ? await tx.getAll(...keys.map((key) => db.doc(`carCommunityIdentityBlocks/${key}`)))
    : [];
  return !isCarCommunityRestricted(data, identities.map((snap) => snap.data() ?? {}));
}

interface Award {
  id: string;
  amount: number;
  ride?: boolean;
  first?: 'profilePicture' | 'garageCar';
}

interface LevelActivity {
  uid: string;
  occurredAt: Date;
  progress?: Partial<LevelProgress>;
  award?: Award;
  convoyId?: string;
}

export async function recordLevelActivity({
  uid, occurredAt, progress = {}, award, convoyId,
}: LevelActivity): Promise<number> {
  const userRef = db.doc(`users/${uid}`);
  const levelRef = db.doc(`levels/${uid}`);
  const launchRef = db.doc(LEVEL_LAUNCH_PATH);
  const eventWeek = stockholmWeekKey(occurredAt);
  const weekRef = levelRef.collection('weeks').doc(eventWeek);
  const activityRef = award || convoyId
    ? levelRef.collection('activities').doc(award?.id ?? `convoy_${convoyId}`)
    : null;

  return db.runTransaction(async (tx) => {
    const startsAt = activeLevelCutoff(await tx.get(launchRef), occurredAt);
    if (!startsAt) return 0;
    const [user, snapshot] = await Promise.all([tx.get(userRef), tx.get(levelRef)]);
    if (!user.exists || user.get('deleted') === true || user.get('suspended') === true ||
        !await canRecordProgress(tx, uid)) return 0;
    const previous = snapshot.data() ?? {};
    if (previous.launchCutoff != null &&
        (!(previous.launchCutoff instanceof Timestamp) || !previous.launchCutoff.isEqual(startsAt))) {
      throw new Error('Level state belongs to another launch.');
    }
    const activity = activityRef ? await tx.get(activityRef) : null;
    if (activity?.exists) return 0;
    // Wait for the cutoff snapshot before deciding whether a pre-existing
    // account is entitled to a first-photo or first-car award.
    if (award?.first && !previous.migratedAt &&
        (user.createTime?.toMillis() ?? 0) < startsAt.toMillis()) {
      throw new Error('First profile award is waiting for level migration.');
    }

    const next = mergeLevelProgress(previous, progress);
    if (convoyId) next.convoysLed = readCount(previous.convoysLed) + 1;
    let xp = Math.min(MAX_XP, readCount(previous.xp));
    const displayWeek = stockholmWeekKey(new Date());
    let weekXp = previous.weekKey === displayWeek ? readCount(previous.weekXp) : 0;
    let awarded = 0;
    const legacyAward = award?.first === 'profilePicture'
      ? previous.legacyProfilePicture === true
      : award?.first === 'garageCar' && previous.legacyGarageCar === true;
    if (award && !legacyAward && xp < MAX_XP) {
      const week = await tx.get(weekRef);
      const currentXp = readCount(week.get('xp'));
      const rides = readCount(week.get('rides'));
      awarded = remainingAward(xp, currentXp, award.ride && rides >= 3 ? 0 : award.amount);
      xp += awarded;
      if (awarded > 0) {
        const updatedWeekXp = currentXp + awarded;
        tx.set(weekRef, { xp: updatedWeekXp, rides: rides + Number(award.ride === true) });
        if (eventWeek === displayWeek) weekXp = updatedWeekXp;
      }
    }
    const level = Math.max(readCount(previous.level), levelForXp(xp, next));
    if (activityRef && (convoyId || readCount(previous.xp) < MAX_XP)) {
      tx.create(activityRef, { awarded });
    }
    if (snapshot.exists && level === previous.level && xp === previous.xp &&
        weekXp === previous.weekXp && displayWeek === previous.weekKey &&
        Object.entries(next).every(([key, value]) => previous[key] === value)) return awarded;
    tx.set(levelRef, { ...next, xp, level, weekKey: displayWeek, weekXp, launchCutoff: startsAt }, { merge: true });
    if (user.get('level') !== level) tx.update(userRef, { level });

    return awarded;
  });
}

/** Prepare permanent friendship milestones before the acceptance transaction writes. */
export async function prepareFriendshipMilestones(
  tx: FirebaseFirestore.Transaction,
  pair: readonly [string, string],
  now: Date,
): Promise<() => void> {
  const startsAt = activeLevelCutoff(await tx.get(db.doc(LEVEL_LAUNCH_PATH)), now);
  if (!startsAt) return () => {};

  const updates = await Promise.all(pair.map(async (uid, index) => {
    const userRef = db.doc(`users/${uid}`);
    const levelRef = db.doc(`levels/${uid}`);
    const [user, snapshot, friends] = await Promise.all([
      tx.get(userRef),
      tx.get(levelRef),
      tx.get(userRef.collection('friends').limit(5)),
    ]);
    const current = snapshot.data() ?? {};
    const otherUid = pair[1 - index];
    if (!user.exists || user.get('deleted') === true || user.get('suspended') === true ||
        current.fiveFriends === true || friends.docs.filter((friend) => friend.id !== otherUid).length < 4 ||
        !await canRecordProgress(tx, uid)) {
      return undefined;
    }
    if (current.launchCutoff != null &&
        (!(current.launchCutoff instanceof Timestamp) || !current.launchCutoff.isEqual(startsAt))) {
      throw new Error('Level state belongs to another launch.');
    }
    const progress = mergeLevelProgress(current, { fiveFriends: true });
    const level = Math.max(readCount(current.level), levelForXp(readCount(current.xp), progress));
    return () => {
      tx.set(levelRef, { ...progress, level, xp: readCount(current.xp), launchCutoff: startsAt }, { merge: true });
      tx.update(userRef, { level });
    };
  }));
  return () => {
    for (const update of updates) update?.();
  };
}
