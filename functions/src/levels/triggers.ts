import { HttpsError } from 'firebase-functions/v2/https';
import { onCall } from '../access/callable';
import { enforceDailyOpenRateLimit } from '../points/dailyOpen';
import { onDocumentCreated, onDocumentWritten } from 'firebase-functions/v2/firestore';
import { adminStorage, db } from '../firebase';
import { stockholmDayKey, readCount } from '../points/points-economy-core';
import { MAX_INSTANCES_MEMBER, MAX_INSTANCES_TRIGGER, CPU_TRIGGER } from '../shared/instanceLimits';
import { requireActiveActor } from '../shared/memberActor';
import { legendProgress, qualifyingConvoyLeader } from './core';
import { activeLevelCutoff, LEVEL_LAUNCH_PATH, recordLevelActivity } from './progress';
import { hasStoredProfileImage, isProfileImagePath } from './profile-image';

const trigger = {
  region: 'europe-west1',
  maxInstances: MAX_INSTANCES_TRIGGER,
  cpu: CPU_TRIGGER,
  concurrency: 1,
  retry: true,
};

export const recordDailyOpen = onCall({
  region: trigger.region,
  maxInstances: MAX_INSTANCES_MEMBER,
  enforceAppCheck: process.env.FUNCTIONS_EMULATOR !== 'true',
}, async (request) => {
  const { uid } = await requireActiveActor(request);
  if (request.data != null &&
      (typeof request.data !== 'object' || Array.isArray(request.data) || Object.keys(request.data).length > 0)) {
    throw new HttpsError('invalid-argument', 'This operation takes no arguments.');
  }
  const occurredAt = new Date();
  if (!activeLevelCutoff(await db.doc(LEVEL_LAUNCH_PATH).get(), occurredAt)) {
    return { awarded: 0, active: false };
  }
  await enforceDailyOpenRateLimit(uid, occurredAt.getTime(), 'levelDailyOpen');
  const day = stockholmDayKey(occurredAt);
  const awarded = await recordLevelActivity({ uid, occurredAt, award: { id: `open_${day}`, amount: 10 } });
  return { awarded, active: true };
});

export const onRideCreated = onDocumentCreated(
  { ...trigger, document: 'rides/{rideId}' },
  async (event) => {
    const data = event.data?.data();
    const occurredAt = event.data?.createTime?.toDate();
    if (typeof data?.userId !== 'string' || !occurredAt ||
        !Number.isFinite(data.distanceMeters) || data.distanceMeters < 5000) return;
    await recordLevelActivity({
      uid: data.userId, occurredAt, award: { id: `ride_${event.params.rideId}`, amount: 30, ride: true },
    });
  },
);

export const onProfileWritten = onDocumentWritten(
  { ...trigger, document: 'users/{uid}' },
  async (event) => {
    const { uid } = event.params;
    const before = event.data?.before.get('avatarPath');
    const after = event.data?.after.get('avatarPath');
    const occurredAt = event.data?.after.updateTime?.toDate();
    if (before === after || !isProfileImagePath(uid, after) || !occurredAt) return;
    if (!activeLevelCutoff(await db.doc(LEVEL_LAUNCH_PATH).get(), occurredAt)) return;
    if (!await hasStoredProfileImage(adminStorage.bucket(), after)) return;
    await recordLevelActivity({
      uid, occurredAt, progress: { profilePicture: true },
      award: { id: 'first_picture', amount: 25, first: 'profilePicture' },
    });
  },
);

export const onVehicleCreated = onDocumentCreated(
  { ...trigger, document: 'vehicles/{vehicleId}' },
  async (event) => {
    const uid = event.data?.get('userId');
    const occurredAt = event.data?.createTime?.toDate();
    if (typeof uid !== 'string' || !occurredAt) return;
    await recordLevelActivity({
      uid, occurredAt, progress: { garageCar: true },
      award: { id: 'first_vehicle', amount: 25, first: 'garageCar' },
    });
  },
);

export const onAttendanceVerified = onDocumentWritten(
  { ...trigger, document: 'eventAttendance/{attendanceId}' },
  async (event) => {
    const before = event.data?.before.data();
    const after = event.data?.after.data();
    const occurredAt = event.data?.after.updateTime?.toDate();
    if (before?.verified === true || after?.verified !== true || !occurredAt ||
        typeof after.userId !== 'string' || typeof after.eventId !== 'string') return;
    await recordLevelActivity({
      uid: after.userId, occurredAt, award: { id: `meet_${after.eventId}`, amount: 50 },
    });
  },
);

export const onMeetQualified = onDocumentWritten(
  { ...trigger, document: 'eventAttendanceCounts/{eventId}' },
  async (event) => {
    const occurredAt = event.data?.after.updateTime?.toDate();
    if (!occurredAt || readCount(event.data?.before.get('verifiedCount')) >= 5 ||
        readCount(event.data?.after.get('verifiedCount')) < 5) return;
    const attendees = await event.data!.after.ref.collection('counted').get();
    // Bound the transaction fan-out when a large meet already has additional attendees.
    for (let i = 0; i < attendees.size; i += 20) {
      await Promise.all(attendees.docs.slice(i, i + 20).map(({ id: uid }) =>
        recordLevelActivity({ uid, occurredAt, progress: { meetFive: true } }),
      ));
    }
  },
);

export const onAttendanceCounted = onDocumentCreated(
  { ...trigger, document: 'eventAttendanceCounts/{eventId}/counted/{uid}' },
  async (event) => {
    const occurredAt = event.data?.createTime?.toDate();
    const count = await event.data?.ref.parent.parent?.get();
    if (!occurredAt || readCount(count?.get('verifiedCount')) < 5) return;
    await recordLevelActivity({ uid: event.params.uid, occurredAt, progress: { meetFive: true } });
  },
);

export const onConvoyEnded = onDocumentWritten(
  { ...trigger, document: 'convoys/{convoyId}' },
  async (event) => {
    const after = event.data?.after.data();
    if (!after || event.data?.before.get('endedAt') != null) return;
    const uid = qualifyingConvoyLeader(after);
    const occurredAt = after.endedAt?.toDate?.();
    if (!uid || !(occurredAt instanceof Date)) return;
    await recordLevelActivity({ uid, occurredAt, convoyId: event.params.convoyId });
  },
);

export const onWavesChanged = onDocumentWritten(
  { ...trigger, document: 'badgeProgress/{uid}' },
  async (event) => {
    const wavesSent = readCount(event.data?.after.get('wavesSent'));
    const occurredAt = event.data?.after.updateTime?.toDate();
    if (!occurredAt || wavesSent <= readCount(event.data?.before.get('wavesSent'))) return;
    await recordLevelActivity({ uid: event.params.uid, occurredAt, progress: { wavesSent } });
  },
);

export const onBadgeEarned = onDocumentCreated(
  { ...trigger, document: 'users/{uid}/badges/{badgeId}' },
  async (event) => {
    const uid = event.params.uid;
    const occurredAt = event.data?.createTime?.toDate();
    if (!occurredAt) return;
    const badges = await db.collection(`users/${uid}/badges`).select('badgeKey').get();
    const keys = badges.docs.flatMap((badge) => {
      const key: unknown = badge.get('badgeKey');
      return typeof key === 'string' ? [key] : [];
    });
    await recordLevelActivity({ uid, occurredAt, progress: legendProgress(keys) });
  },
);
