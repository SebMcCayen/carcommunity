import { FieldPath, FieldValue, Timestamp, type DocumentData, type Firestore } from 'firebase-admin/firestore';
import {
  legendProgress, levelForXp, MAX_XP, mergeLevelProgress, qualifyingConvoyLeader, type LevelProgress,
} from './core';
import { summarizeLegacyPoints } from './migration-core';
import { isProfileImagePath } from './profile-image';

type VerifyProfileImage = (path: string) => Promise<boolean>;

function counter(value: unknown): number {
  return typeof value === 'number' && Number.isSafeInteger(value) && value >= 0 ? value : 0;
}

function eligibleProfile(profile: DocumentData | undefined): boolean {
  // Suspended members can be reinstated. Keep their history available for that
  // eventuality; their access and ongoing awards remain blocked by existing gates.
  return profile != null && profile.deleted !== true;
}

/** Firestore evidence uses a common instant. Storage confirms the historical image path. */
async function projectAccount(
  db: Firestore, uid: string, readTime: Timestamp, verifyProfileImage: VerifyProfileImage,
) {
  const user = db.collection('users').doc(uid);
  const ledger = db.collection('pointsLedger').doc(uid);
  const badgeProgress = db.collection('badgeProgress').doc(uid);
  return db.runTransaction(async (tx) => {
    const [member, oldBalance, counters] = await tx.getAll(
      user, ledger, badgeProgress,
      { fieldMask: ['avatarPath', 'deleted', 'suspended', 'isTestAccount', 'isTestUser', 'isDemo',
        'balance', 'wavesSent', 'vehiclesInGarage', 'completedEventsAttended', 'convoysLed'] },
    );
    const profile = member?.data();
    if (!eligibleProfile(profile)) return null;

    const [history, garage, friends, badges, attendance, created, owned] = await Promise.all([
      tx.get(ledger.collection('entries').select(
        'transactionType', 'source', 'amount', 'relatedEntityId', 'test',
      )),
      tx.get(db.collection('vehicles').where('userId', '==', uid).limit(1).select()),
      tx.get(user.collection('friends').select()),
      tx.get(user.collection('badges').select()),
      // Reading the per-account durable badge credits suffices for all
      // recorded attendance. The event tally is kept after raw fixes expire.
      tx.get(badgeProgress.collection('attendanceCredits').select()),
      tx.get(db.collection('convoys').where('createdByUid', '==', uid)
        .select('createdByUid', 'ownerUid', 'endedAt', 'members')),
      tx.get(db.collection('convoys').where('ownerUid', '==', uid)
        .select('createdByUid', 'ownerUid', 'endedAt', 'members')),
    ]);

    const testAccount = profile?.isTestAccount === true ||
      profile?.isTestUser === true || profile?.isDemo === true;
    const entries = history.docs.map((entry) => ({
      ...entry.data(), id: entry.id, ...(testAccount ? { test: true } : {}),
    }));
    const totals = summarizeLegacyPoints(entries);
    const keys = badges.docs.map(({ id }) => id);
    const bestAttendance = await Promise.all(attendance.docs.map(async ({ id }) => {
      const tally = await tx.get(db.collection('eventAttendanceCounts').doc(id));
      return tally.exists ? counter(tally.get('verifiedCount')) : undefined;
    }));
    const convoys = new Map([...created.docs, ...owned.docs].map((doc) => [doc.id, doc.data()]));
    const convoyCount = [...convoys.values()].filter((convoy) =>
      convoy.endedAt instanceof Timestamp && qualifyingConvoyLeader(convoy) === uid).length;
    const friendsConfirmed = await Promise.all(friends.docs.map(async ({ id }) => {
      if (id === uid) return false;
      const reciprocal = await tx.get(db.collection('users').doc(id).collection('friends').doc(uid));
      return reciprocal.exists;
    }));
    const storedAvatar = profile?.avatarPath;
    const path = isProfileImagePath(uid, storedAvatar) ? storedAvatar : undefined;
    const profilePicture = path !== undefined && await verifyProfileImage(path);
    const progress: LevelProgress = {
      profilePicture,
      garageCar: !garage.empty || keys.includes('garage_created') ||
        counter(counters?.get('vehiclesInGarage')) > 0,
      fiveFriends: friendsConfirmed.filter(Boolean).length >= 5,
      wavesSent: counter(counters?.get('wavesSent')),
      meetFive: bestAttendance.some((count) => (count ?? 0) >= 5),
      convoysLed: convoyCount,
      ...legendProgress(keys),
    };
    const balance = counter(oldBalance?.get('balance'));
    return {
      progress,
      totals,
      transactionCount: entries.length,
      balance,
      balanceMismatch: balance !== totals.netLedgerPoints,
      potentialMissingAttendance: bestAttendance.some((count) => count === undefined) ||
        counter(counters?.get('completedEventsAttended')) > attendance.size,
      unverifiableFriendships: friendsConfirmed.filter(Boolean).length !== friends.size,
      potentialMissingConvoys: counter(counters?.get('convoysLed')) > convoyCount,
      missingStoredProfileImage: path !== undefined && !profilePicture,
    };
  }, { readOnly: true, readTime });
}

function launchRef(db: Firestore) {
  return db.collection('levelsConfig').doc('launch');
}

function launchMatches(data: DocumentData | undefined, cutoff: Timestamp): boolean {
  return data?.active === true && sameCutoff(data.startsAt, cutoff);
}

function sameCutoff(value: unknown, cutoff: Timestamp): boolean {
  return value instanceof Timestamp && value.isEqual(cutoff);
}

function hasConflictingCutoff(state: DocumentData, cutoff: Timestamp): boolean {
  return (state.migratedAt != null && !sameCutoff(state.migrationCutoff, cutoff)) ||
    (state.launchCutoff != null && !sameCutoff(state.launchCutoff, cutoff));
}

/** Arm a future cutoff without overwriting an existing launch. */
export async function prepareLevelLaunch(db: Firestore, cutoff: Timestamp): Promise<void> {
  await db.runTransaction(async (tx) => {
    if (cutoff.toMillis() <= Date.now()) throw new Error('The launch cutoff must be in the future.');
    const ref = launchRef(db);
    const old = await tx.get(ref);
    if (launchMatches(old.data(), cutoff)) return;
    if (old.exists) throw new Error('A different launch already exists.');
    tx.create(ref, { startsAt: cutoff, active: true, preparedAt: FieldValue.serverTimestamp() });
  });
}

/** An already-started launch needs an operational rollback rather than deletion. */
export async function cancelPreparedLevelLaunch(db: Firestore, cutoff: Timestamp): Promise<void> {
  await db.runTransaction(async (tx) => {
    const ref = launchRef(db);
    const launch = await tx.get(ref);
    if (!launchMatches(launch.data(), cutoff) || cutoff.toMillis() <= Date.now()) {
      throw new Error('Cancel requires a matching launch whose cutoff has not passed.');
    }
    tx.delete(ref);
  });
}

type Projection = NonNullable<Awaited<ReturnType<typeof projectAccount>>>;

async function importAccount(db: Firestore, uid: string, cutoff: Timestamp, plan: Projection) {
  const user = db.collection('users').doc(uid);
  const state = db.collection('levels').doc(uid);
  return db.runTransaction(async (tx) => {
    const [launch, member, current] = await tx.getAll(launchRef(db), user, state);
    if (!launchMatches(launch?.data(), cutoff)) throw new Error('The approved launch cutoff changed.');
    if (!eligibleProfile(member?.data())) return 'ineligible';
    const old = current?.data() ?? {};
    if (hasConflictingCutoff(old, cutoff)) throw new Error('Existing level state belongs to another launch.');
    if (old.migratedAt != null) return 'already imported';

    const imported = plan.progress;
    const progress = mergeLevelProgress(old, imported);
    // Runtime credits only endings on or after the cutoff.
    progress.convoysLed = imported.convoysLed + counter(old.convoysLed);
    const xp = Math.min(MAX_XP, counter(old.xp) + plan.totals.startXp);
    const level = Math.max(counter(old.level), levelForXp(xp, progress));
    tx.set(state, {
      ...progress,
      xp,
      level,
      weekXp: counter(old.weekXp),
      legacyProfilePicture: imported.profilePicture,
      legacyGarageCar: imported.garageCar,
      migratedAt: FieldValue.serverTimestamp(),
      migrationCutoff: cutoff,
      launchCutoff: cutoff,
      startXp: plan.totals.startXp,
      startLevel: levelForXp(plan.totals.startXp, imported),
    }, { merge: true });
    tx.update(user, { level });
    return 'imported';
  });
}

async function* memberIds(db: Firestore): AsyncGenerator<string> {
  const allUsers = db.collection('users').select().orderBy(FieldPath.documentId()).limit(250);
  let after: string | undefined;
  for (;;) {
    const page = await (after ? allUsers.startAfter(after) : allUsers).get();
    for (const user of page.docs) yield user.id;
    after = page.docs.at(-1)?.id;
    if (!after || page.size < 250) return;
  }
}

export async function runLevelMigration(
  db: Firestore,
  cutoff: Timestamp,
  options: { apply: boolean; details: boolean; verifyProfileImage: VerifyProfileImage; applyUndisputed?: boolean },
) {
  const ref = launchRef(db);
  if (options.apply &&
      (cutoff.toMillis() > Date.now() || !launchMatches((await ref.get()).data(), cutoff))) {
    throw new Error('Apply requires a prepared launch and the exact cutoff to have passed.');
  }
  // Restrict legacy credit by Firestore commit time, never by client clocks or
  // when a delayed KP trigger says the underlying activity took place. Read
  // one microsecond before live awards start at the common cutoff.
  const readTime = Date.now() >= cutoff.toMillis()
    ? new Timestamp(
      cutoff.nanoseconds === 0 ? cutoff.seconds - 1 : cutoff.seconds,
      cutoff.nanoseconds === 0 ? 999_999_000 : cutoff.nanoseconds - 1000,
    )
    : Timestamp.now();
  const summary = {
    mode: options.apply ? 'apply' : 'dry run',
    cutoff: cutoff.toDate().toISOString(),
    evidenceAt: readTime.toDate().toISOString(),
    alreadyImported: 0,
    imported: 0,
    skipped: 0,
    incompatibleLaunchAccounts: 0,
    planned: 0,
    transactionCount: 0,
    balances: 0,
    eligiblePoints: 0,
    startXp: 0,
    startLevels: {} as Record<number, number>,
    balanceMismatches: 0,
    entriesRequiringReview: 0,
    accountsRequiringReview: 0,
    accountsWithoutStoredProfileImage: 0,
    accountsWithIncompleteFriendships: 0,
    accountsWithAttendanceGaps: 0,
    accountsWithHigherBadgeConvoyCount: 0,
  };
  const plans = new Map<string, Projection>();
  const details = [];
  for await (const uid of memberIds(db)) {
    const state = await db.collection('levels').doc(uid).get();
    if (hasConflictingCutoff(state.data() ?? {}, cutoff)) {
      summary.incompatibleLaunchAccounts++;
      continue;
    }
    if (state.get('migratedAt') != null) {
      summary.alreadyImported++;
      continue;
    }
    const plan = await projectAccount(db, uid, readTime, options.verifyProfileImage);
    if (!plan) {
      summary.skipped++;
      continue;
    }
    const { progress, totals } = plan;
    const reviewEntries = totals.unclassifiedEarnings + totals.invalidAmounts + totals.unmatchedReversals;
    const disputed = plan.balanceMismatch || reviewEntries > 0;
    if (!disputed) plans.set(uid, plan);
    const xp = totals.startXp;
    const level = levelForXp(xp, progress);
    summary.planned++;
    summary.startLevels[level] = (summary.startLevels[level] ?? 0) + 1;
    summary.transactionCount += plan.transactionCount;
    summary.balances += plan.balance;
    summary.eligiblePoints += totals.eligiblePoints;
    summary.startXp += xp;
    summary.balanceMismatches += Number(plan.balanceMismatch);
    summary.entriesRequiringReview += reviewEntries;
    summary.accountsRequiringReview += Number(disputed);
    summary.accountsWithoutStoredProfileImage += Number(plan.missingStoredProfileImage);
    summary.accountsWithIncompleteFriendships += Number(plan.unverifiableFriendships);
    summary.accountsWithAttendanceGaps += Number(plan.potentialMissingAttendance);
    summary.accountsWithHigherBadgeConvoyCount += Number(plan.potentialMissingConvoys);
    if (options.details) details.push({
      balance: plan.balance,
      eligiblePoints: totals.eligiblePoints,
      xp,
      level,
      disputed,
      missingStoredProfileImage: plan.missingStoredProfileImage,
      ...progress,
    });
  }
  const preflightFailed = summary.accountsRequiringReview > 0 || summary.incompatibleLaunchAccounts > 0;
  const mayApply = summary.incompatibleLaunchAccounts === 0 &&
    (summary.accountsRequiringReview === 0 || options.applyUndisputed === true);
  if (options.apply && mayApply) {
    for (const [uid, plan] of plans) {
      const outcome = await importAccount(db, uid, cutoff, plan);
      if (outcome === 'imported') summary.imported++;
      else if (outcome === 'already imported') summary.alreadyImported++;
      else summary.skipped++;
    }
  }
  // Counts or anonymised rows only. UIDs, names and locations stay in Firestore.
  return { ...summary, preflightFailed, ...(options.details ? { details } : {}) };
}
