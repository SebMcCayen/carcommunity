import { deleteApp, initializeApp, type App } from 'firebase-admin/app';
import { getFirestore, Timestamp, type Firestore } from 'firebase-admin/firestore';
import { afterAll, beforeAll, expect, it } from 'vitest';
import { cancelPreparedLevelLaunch, prepareLevelLaunch, runLevelMigration } from './migration';

let app: App;
let db: Firestore;

beforeAll(() => {
  if (!process.env.FIRESTORE_EMULATOR_HOST) throw new Error('Firestore emulator is required.');
  // Isolate preflight from the other suites' synthetic points data.
  app = initializeApp({ projectId: `demo-levels-migration-${process.pid}` }, 'levels-migration');
  db = getFirestore(app);
});

afterAll(async () => {
  if (app) await deleteApp(app);
});

it('pins historical evidence, preserves live counters and applies only once', async () => {
  const uid = 'levels-member';
  const disputedUid = 'levels-pending-ledger';
  const legacyAvatar = `profileImages/${uid}/first.jpg`;
  const verifyProfileImage = async (path: string) => path === legacyAvatar;
  const previewOptions = { apply: false, details: true, verifyProfileImage };
  const applyOptions = { apply: true, details: false, verifyProfileImage };
  const launch = db.doc('levelsConfig/launch');
  const profile = db.doc(`users/${uid}`);
  const state = db.doc(`levels/${uid}`);
  const ledger = db.doc(`pointsLedger/${uid}`);
  const future = Timestamp.fromMillis(Date.now() + 60_000);
  await prepareLevelLaunch(db, future);
  await prepareLevelLaunch(db, future);
  await expect(prepareLevelLaunch(db, Timestamp.fromMillis(future.toMillis() + 60_000)))
    .rejects.toThrow('A different launch');
  await expect(runLevelMigration(db, future, applyOptions))
    .rejects.toThrow('the exact cutoff to have passed');
  await cancelPreparedLevelLaunch(db, future);
  expect((await launch.get()).exists).toBe(false);

  const batch = db.batch();
  batch.create(profile, { avatarPath: legacyAvatar });
  batch.create(db.doc(`users/${disputedUid}`), {
    avatarPath: `profileImages/${disputedUid}/removed.jpg`,
  });
  batch.create(db.doc(`pointsLedger/${disputedUid}`), { balance: 100 });
  batch.create(db.doc('vehicles/legacy-car'), { userId: uid });
  batch.create(ledger, { balance: 5_780 });
  const oldEntry = ledger.collection('entries').doc('old-ride');
  batch.create(oldEntry, { transactionType: 'earn', source: 'system', amount: 5_780 });
  batch.create(db.doc(`badgeProgress/${uid}`), {
    wavesSent: 21, completedEventsAttended: 1, convoysLed: 2,
  });
  batch.create(db.doc(`badgeProgress/${uid}/attendanceCredits/legacy-event`), {});
  batch.create(db.doc('eventAttendanceCounts/legacy-event'), { verifiedCount: 5 });
  for (const badge of ['vagfarare_guld', 'trogen_silver', 'samlare_silver']) {
    batch.create(profile.collection('badges').doc(badge), {});
  }
  for (const id of ['one', 'two']) {
    batch.create(db.doc(`convoys/legacy-${id}`), {
      createdByUid: uid,
      ownerUid: uid,
      endedAt: Timestamp.now(),
      members: { driverA: { inviteStatus: 'accepted' }, driverB: { inviteStatus: 'accepted' } },
    });
  }
  const results = await batch.commit();
  const cutoff = Timestamp.fromMillis(Math.ceil(results[0]!.writeTime.toMillis()) + 1);
  await launch.set({ active: true, startsAt: cutoff });

  await state.set({
    xp: 60, weekKey: '2026-W52', weekXp: 60, convoysLed: 1, fiveFriends: true, wavesSent: 25,
  });
  const late = db.batch();
  late.update(ledger, { balance: 5_810 });
  late.create(ledger.collection('entries').doc('late-kp'), {
    transactionType: 'earn', source: 'system', amount: 30,
  });
  await late.commit();

  const preview = await runLevelMigration(db, cutoff, previewOptions);
  expect(preview).toMatchObject({
    preflightFailed: true,
    planned: 2,
    accountsRequiringReview: 1,
    accountsWithoutStoredProfileImage: 1,
    transactionCount: 1,
    eligiblePoints: 5_780,
    startXp: 1926,
    startLevels: { 1: 1, 19: 1 },
  });
  expect((await state.get()).get('xp')).toBe(60);
  expect((await profile.get()).get('level')).toBeUndefined();

  expect(await runLevelMigration(db, cutoff, applyOptions))
    .toMatchObject({ preflightFailed: true, imported: 0 });
  const apply = await runLevelMigration(db, cutoff, { ...applyOptions, applyUndisputed: true });
  expect(apply.imported).toBe(1);
  expect(apply.accountsRequiringReview).toBe(1);
  expect((await db.doc(`levels/${disputedUid}`).get()).exists).toBe(false);
  expect((await state.get()).data()).toMatchObject({
    xp: 1986,
    startXp: 1926,
    startLevel: 19,
    level: 24,
    profilePicture: true,
    garageCar: true,
    fiveFriends: true,
    wavesSent: 25,
    meetFive: true,
    convoysLed: 3,
    silverCategories: 3,
    goldCategories: 1,
    weekKey: '2026-W52',
    weekXp: 60,
  });
  expect((await profile.get()).get('level')).toBe(24);
  expect((await ledger.get()).get('balance')).toBe(5_810);
  expect((await oldEntry.get()).get('amount')).toBe(5_780);
  expect(await runLevelMigration(db, cutoff, { ...applyOptions, applyUndisputed: true }))
    .toMatchObject({ alreadyImported: 1, imported: 0 });
  const differentCutoff = Timestamp.fromMillis(cutoff.toMillis() - 1);
  expect(await runLevelMigration(db, differentCutoff, previewOptions))
    .toMatchObject({ incompatibleLaunchAccounts: 1, preflightFailed: true });
  expect((await state.get()).get('xp')).toBe(1986);
});
