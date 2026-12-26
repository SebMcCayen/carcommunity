import { isBadgeKey } from '../badges/badge-core';
import { MAX_START_XP } from './core';

const LEGACY_XP_SOURCES = new Set(['badge', 'event', 'garage', 'system']);
const GAME_SOURCES = new Set(['crown_hunt', 'future_crown_hunt', 'perk_shop', 'perk_trap']);

export interface LegacyEntry {
  id: string;
  transactionType?: unknown;
  source?: unknown;
  amount?: unknown;
  relatedEntityId?: unknown;
  test?: unknown;
}

export interface LegacyPointsSummary {
  eligiblePoints: number;
  startXp: number;
  netLedgerPoints: number;
  unclassifiedEarnings: number;
  invalidAmounts: number;
  unmatchedReversals: number;
}

function isGameBadge(entry: LegacyEntry): boolean {
  return entry.source === 'badge' &&
    typeof entry.relatedEntityId === 'string' &&
    /^(kronjagare_|sasong(?:smastare)?_)/.test(entry.relatedEntityId);
}

/** Callers supply only entries present immediately before the common cutoff. */
export function summarizeLegacyPoints(entries: Iterable<LegacyEntry>): LegacyPointsSummary {
  const earned = new Map<string, number>();
  const amounts = new Map<string, number>();
  const reversals: LegacyEntry[] = [];
  let netLedgerPoints = 0;
  let invalidAmounts = 0;
  let unclassifiedEarnings = 0;
  for (const entry of entries) {
    const amount = entry.amount;
    if (typeof amount !== 'number' || !Number.isSafeInteger(amount) || amount === 0) {
      invalidAmounts++;
      continue;
    }

    amounts.set(entry.id, amount);
    netLedgerPoints += amount;
    if (entry.transactionType === 'reversal') {
      if (amount < 0 && !GAME_SOURCES.has(String(entry.source))) reversals.push(entry);
      continue;
    }
    if (entry.transactionType !== 'earn' || entry.test === true ||
        GAME_SOURCES.has(String(entry.source)) || isGameBadge(entry) ||
        entry.source === 'admin_adjustment') {
      continue;
    }
    if (amount < 0 || !LEGACY_XP_SOURCES.has(String(entry.source)) ||
        (entry.source === 'badge' && !isBadgeKey(entry.relatedEntityId))) {
      unclassifiedEarnings++;
      continue;
    }
    earned.set(entry.id, amount);
  }

  // Only a reversal of a credited award can remove legacy XP. Reversing a
  // purchase returns spendable KP and does not create experience.
  let unmatchedReversals = 0;
  for (const entry of reversals) {
    const originalId = entry.relatedEntityId;
    if (typeof originalId !== 'string' || entry.id !== `reversal_${originalId}` ||
        typeof entry.amount !== 'number' || amounts.get(originalId) !== -entry.amount) {
      unmatchedReversals++;
    } else {
      earned.delete(originalId);
    }
  }
  const eligiblePoints = [...earned.values()].reduce((sum, amount) => sum + amount, 0);
  return {
    eligiblePoints,
    startXp: Math.min(MAX_START_XP, Math.floor(eligiblePoints / 3)),
    netLedgerPoints,
    unclassifiedEarnings,
    invalidAmounts,
    unmatchedReversals,
  };
}
