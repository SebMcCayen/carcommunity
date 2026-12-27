#!/usr/bin/env node
import { applicationDefault, deleteApp, initializeApp } from 'firebase-admin/app';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';
import { getStorage } from 'firebase-admin/storage';
import { parseArgs } from 'node:util';
import {
  cancelPreparedLevelLaunch,
  prepareLevelLaunch,
  runLevelMigration,
} from '../lib/levels/migration.js';
import { hasStoredProfileImage } from '../lib/levels/profile-image.js';

async function main() {
  const { values } = parseArgs({
    options: {
      project: { type: 'string' },
      cutoff: { type: 'string' },
      prepare: { type: 'boolean' },
      cancel: { type: 'boolean' },
      apply: { type: 'boolean' },
      'apply-undisputed': { type: 'boolean' },
      'storage-bucket': { type: 'string' },
      details: { type: 'boolean' },
    },
  });
  const { project, cutoff, prepare, cancel, apply, details, 'apply-undisputed': applyUndisputed } = values;
  if (!project || !cutoff || !/^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:00Z$/.test(cutoff) ||
      Number.isNaN(Date.parse(cutoff))) {
    throw new Error('Use --project PROJECT_ID --cutoff YYYY-MM-DDTHH:MM:00Z (whole UTC minute).');
  }
  if (new Date(cutoff).toISOString() !== cutoff.replace(/Z$/, '.000Z')) {
    throw new Error('Invalid cutoff date.');
  }
  if ([prepare, cancel, apply].filter(Boolean).length > 1) {
    throw new Error('Use at most one of --prepare, --cancel and --apply.');
  }
  if (applyUndisputed && !apply) throw new Error('--apply-undisputed requires --apply.');

  const localFirestore = !!process.env.FIRESTORE_EMULATOR_HOST;
  const app = initializeApp({
    projectId: project,
    storageBucket: values['storage-bucket'] ??
      (localFirestore ? `${project}.appspot.com` : `${project}.firebasestorage.app`),
    ...(localFirestore ? {} : { credential: applicationDefault() }),
  });
  try {
    const db = getFirestore(app);
    const startsAt = Timestamp.fromDate(new Date(cutoff));
    if (prepare) {
      await prepareLevelLaunch(db, startsAt);
      console.log(JSON.stringify({ project, preparedCutoff: cutoff }));
    } else if (cancel) {
      await cancelPreparedLevelLaunch(db, startsAt);
      console.log(JSON.stringify({ project, cancelledCutoff: cutoff }));
    } else {
      const report = await runLevelMigration(db, startsAt, {
        apply: !!apply,
        details: !!details,
        applyUndisputed,
        verifyProfileImage: (path) => {
          if (localFirestore && !process.env.FIREBASE_STORAGE_EMULATOR_HOST) {
            throw new Error('Profile-image verification with local Firestore requires local Storage.');
          }
          return hasStoredProfileImage(getStorage(app).bucket(), path);
        },
      });
      console.log(JSON.stringify({ project, ...report }, null, 2));
      if (report.preflightFailed) process.exitCode = 1;
    }
  } finally {
    await deleteApp(app);
  }
}

main().catch((error) => {
  console.error('[levels migration]', error);
  process.exitCode = 1;
});
