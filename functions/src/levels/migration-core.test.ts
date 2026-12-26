import { describe, expect, it } from 'vitest';
import { summarizeLegacyPoints, type LegacyEntry } from './migration-core';

function earning(id: string, source: string, amount: number, relatedEntityId?: string): LegacyEntry {
  return { id, source, amount, relatedEntityId, transactionType: 'earn' };
}

describe('legacy points migration', () => {
  it('converts earned non-game points independently of the spendable balance', () => {
    const result = summarizeLegacyPoints([
      earning('ride', 'system', 2_350),
      earning('game', 'crown_hunt', 18_260),
      earning('game_legacy', 'future_crown_hunt', 75),
      earning('game_badge', 'badge', 125, 'kronjagare_guld'),
      earning('game_season', 'badge', 100, 'sasongsmastare_guld'),
      earning('game_podium', 'badge', 50, 'sasong_silver'),
      earning('game_trap', 'perk_trap', 10),
      earning('manual', 'admin_adjustment', 500),
      { ...earning('test', 'system', 250), test: true },
      { id: 'spent', source: 'perk_shop', transactionType: 'spend', amount: -2_410 },
    ]);
    expect(result.eligiblePoints).toBe(2_350);
    expect(result.netLedgerPoints).toBe(19_310);
    expect(result.startXp).toBe(783);
    expect(result.unclassifiedEarnings).toBe(0);
  });

  it('excludes reversals of credited earnings and ignores returned purchases', () => {
    const result = summarizeLegacyPoints([
      earning('garage', 'garage', 25),
      earning('badge', 'badge', 50, 'samlare_brons'),
      earning('crown', 'crown_hunt', 100),
      { id: 'spent', transactionType: 'spend', source: 'perk_shop', amount: -15 },
      { id: 'reversal_garage', transactionType: 'reversal', source: 'garage',
        amount: -25, relatedEntityId: 'garage' },
      { id: 'reversal_crown', transactionType: 'reversal', source: 'crown_hunt',
        amount: -100, relatedEntityId: 'crown' },
      { id: 'reversal_spent', transactionType: 'reversal', source: 'perk_shop',
        amount: 15, relatedEntityId: 'spent' },
    ]);
    expect(result.eligiblePoints).toBe(50);
    expect(result.startXp).toBe(16);
    expect(result.netLedgerPoints).toBe(50);
    expect(result.unmatchedReversals).toBe(0);
  });

  it('flags malformed entries and reversals for review', () => {
    const result = summarizeLegacyPoints([
      earning('future', 'unknown', 100),
      earning('bad_amount', 'garage', 2.5),
      earning('unknown_badge', 'badge', 100, 'new_badge'),
      { id: 'reversal_missing', transactionType: 'reversal', source: 'garage',
        amount: -25, relatedEntityId: 'missing' },
    ]);
    expect(result).toMatchObject({
      eligiblePoints: 0,
      invalidAmounts: 1,
      unclassifiedEarnings: 2,
      unmatchedReversals: 1,
    });
  });

  it('caps the per-account seed at 4,700 XP', () => {
    expect(summarizeLegacyPoints([earning('drives', 'system', 90_000)]).startXp).toBe(4_700);
    expect(summarizeLegacyPoints([]).startXp).toBe(0);
  });
});
