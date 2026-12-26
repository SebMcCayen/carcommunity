#!/usr/bin/env node
import { applicationDefault, deleteApp, initializeApp } from 'firebase-admin/app';
import { getFirestore, Timestamp } from 'firebase-admin/firestore';
import { parseArgs } from 'node:util';
import {
  cancelPreparedLevelLaunch,
  prepareLevelLaunch,
  runLevelMigration,
} from '../lib/levels/migration.js';

async function main() {
  const { values } = parseArgs({
    options: {
      project: { type: 'string' },
      cutoff: { type: 'string' },
      prepare: { type: 'boolean' },
      cancel: { type: 'boolean' },
      apply: { type: 'boolean' },
      details: { type: 'boolean' },
    },
  });
  const { project, cutoff, prepare, cancel, apply, details } = values;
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

  const app = initializeApp({
    projectId: project,
    ...(process.env.FIRESTORE_EMULATOR_HOST ? {} : { credential: applicationDefault() }),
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
      const report = await runLevelMigration(db, startsAt, { apply: !!apply, details: !!details });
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
