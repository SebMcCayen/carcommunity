import { describe, expect, it } from 'vitest';
import {
  LEVEL_PROGRESS_DEFAULTS, LEVEL_XP, levelForXp, legendProgress,
  mergeLevelProgress, qualifyingConvoyLeader, remainingAward,
} from './core';

const complete = {
  profilePicture: true,
  garageCar: true,
  fiveFriends: true,
  wavesSent: 20,
  meetFive: true,
  convoysLed: 3,
  silverCategories: 3,
  goldCategories: 1,
};

describe('levels', () => {
  it('unlocks every threshold and then stops at 50', () => {
    expect(LEVEL_XP).toHaveLength(50);
    expect([LEVEL_XP[9], LEVEL_XP[19], LEVEL_XP[29], LEVEL_XP[39], LEVEL_XP[49]])
      .toEqual([200, 1250, 3300, 6350, 10400]);
    for (const [index, threshold] of LEVEL_XP.entries()) {
      expect(levelForXp(threshold, complete)).toBe(index + 1);
      expect(levelForXp(threshold - 1, complete)).toBe(Math.max(1, index));
    }
    expect(levelForXp(100_000, complete)).toBe(50);
  });

  it.each([
    ['profilePicture', false, 9], ['garageCar', false, 9],
    ['fiveFriends', false, 19], ['wavesSent', 19, 19],
    ['meetFive', false, 29], ['convoysLed', 2, 39],
    ['silverCategories', 2, 49], ['goldCategories', 0, 49],
  ] as const)('holds at the first missing %s requirement', (key, value, ceiling) => {
    expect(levelForXp(10_400, { ...complete, [key]: value })).toBe(ceiling);
  });

  it('preserves proven challenges and releases held experience', () => {
    const blocked = { ...complete, fiveFriends: false };
    expect(levelForXp(1926, blocked)).toBe(19);
    const unlocked = mergeLevelProgress(blocked, { fiveFriends: true });
    expect(levelForXp(1926, unlocked)).toBe(23);
    expect(mergeLevelProgress(unlocked, LEVEL_PROGRESS_DEFAULTS)).toEqual(complete);
  });

  it('clips a single award against each cap', () => {
    expect(remainingAward(1000, 190, 50)).toBe(10);
    expect(remainingAward(10399, 0, 25)).toBe(1);
    expect(remainingAward(10400, 0, 25)).toBe(0);
    expect(remainingAward(5000, 200, 50)).toBe(0);
  });

  it('counts unique level-qualified badge ladders without Crown Hunt', () => {
    expect(legendProgress([
      'kronjagare_guld', 'sasong_guld', 'vagfarare_silver', 'vagfarare_guld',
      'vagfarare_platina', 'samlare_silver', 'vinkare_brons',
    ])).toEqual({ silverCategories: 2, goldCategories: 1 });
  });

  it('qualifies the organizer only with two confirmed participants', () => {
    const convoy = {
      endedAt: new Date(), createdByUid: 'host', ownerUid: 'other',
      members: { host: { inviteStatus: 'accepted' }, other: { inviteStatus: 'accepted' } },
    };
    expect(qualifyingConvoyLeader(convoy)).toBeNull();
    expect(qualifyingConvoyLeader({
      ...convoy, members: { ...convoy.members, third: { inviteStatus: 'accepted' } },
    })).toBe('host');
  });
});
