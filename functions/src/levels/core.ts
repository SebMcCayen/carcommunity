export const WEEKLY_XP_LIMIT = 200;
export const MAX_XP = 10_400;
export const MAX_START_XP = 4_700;
export const LEVEL_XP = [
  0, 5, 15, 30, 50, 70, 95, 125, 160, 200,
  ...Array.from({ length: 40 }, (_, i) => 200 + 55 * (i + 1) + 5 * (i + 1) ** 2),
];

export interface LevelProgress {
  profilePicture: boolean;
  garageCar: boolean;
  fiveFriends: boolean;
  wavesSent: number;
  meetFive: boolean;
  convoysLed: number;
  silverCategories: number;
  goldCategories: number;
}

export const LEVEL_PROGRESS_DEFAULTS: LevelProgress = {
  profilePicture: false,
  garageCar: false,
  fiveFriends: false,
  wavesSent: 0,
  meetFive: false,
  convoysLed: 0,
  silverCategories: 0,
  goldCategories: 0,
};

export function levelForXp(xp: number, progress: LevelProgress): number {
  const limits = [
    progress.profilePicture && progress.garageCar,
    progress.fiveFriends && progress.wavesSent >= 20,
    progress.meetFive,
    progress.convoysLed >= 3,
    progress.silverCategories >= 3 && progress.goldCategories >= 1,
  ];
  const pending = limits.indexOf(false);
  const ceiling = pending < 0 ? 50 : (pending + 1) * 10 - 1;
  let level = 1;
  while (level < ceiling && xp >= (LEVEL_XP[level] ?? Infinity)) level += 1;
  return level;
}

export function remainingAward(xp: number, weekXp: number, requested: number): number {
  return Math.max(0, Math.min(MAX_XP - xp, WEEKLY_XP_LIMIT - weekXp, requested));
}

export function mergeLevelProgress(
  current: Partial<LevelProgress>,
  evidence: Partial<LevelProgress>,
): LevelProgress {
  return {
    profilePicture: current.profilePicture === true || evidence.profilePicture === true,
    garageCar: current.garageCar === true || evidence.garageCar === true,
    fiveFriends: current.fiveFriends === true || evidence.fiveFriends === true,
    wavesSent: Math.max(current.wavesSent ?? 0, evidence.wavesSent ?? 0),
    meetFive: current.meetFive === true || evidence.meetFive === true,
    convoysLed: Math.max(current.convoysLed ?? 0, evidence.convoysLed ?? 0),
    silverCategories: Math.max(current.silverCategories ?? 0, evidence.silverCategories ?? 0),
    goldCategories: Math.max(current.goldCategories ?? 0, evidence.goldCategories ?? 0),
  };
}

export function qualifyingConvoyLeader(data: FirebaseFirestore.DocumentData): string | null {
  const uid = data.createdByUid || data.ownerUid;
  if (typeof uid !== 'string' || !uid || !data.endedAt) return null;
  const accepted = Object.entries(data.members ?? {}).filter(
    ([member, entry]) => member !== uid && (entry as { inviteStatus?: string } | null)?.inviteStatus === 'accepted',
  );
  return accepted.length >= 2 ? uid : null;
}

const legendLadders = ['vagfarare', 'trogen', 'samlare', 'traffrav', 'vinkare', 'konvojledare'];

export function legendProgress(keys: Iterable<string>): Pick<LevelProgress, 'silverCategories' | 'goldCategories'> {
  const held = new Set(keys);
  let silverCategories = 0;
  let goldCategories = 0;
  for (const ladder of legendLadders) {
    const gold = held.has(ladder + '_guld') || held.has(ladder + '_platina');
    if (gold || held.has(ladder + '_silver')) silverCategories++;
    if (gold) goldCategories++;
  }
  return { silverCategories, goldCategories };
}
