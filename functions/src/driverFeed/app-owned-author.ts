import type { DocumentData, Firestore, Transaction } from 'firebase-admin/firestore';
import { documentId } from './contract';

// Driver owns both projections. This resolves authors for content and safety
// actions only. The caller must first rule out a canonical member at this UID.
export async function readAppOwnedDriverAuthor(
  tx: Transaction,
  db: Firestore,
  uid: string,
  driverAccount?: DocumentData,
): Promise<{ displayName: string; handle: string; avatarPath: unknown } | null> {
  if (!uid.startsWith('driver_app_') || !documentId.safeParse(uid).success) return null;
  const account = driverAccount ?? (await tx.get(db.doc(`driverUsers/${uid}`))).data();
  if (account?.profileKind !== 'appOwned' || account.status !== 'active') return null;

  const profile = (await tx.get(db.doc(`driverProfiles/${uid}`))).data();
  if (profile?.profileKind !== 'appOwned' || profile.status !== 'active') return null;
  const { displayName, handle, avatarPath } = profile;
  if (
    typeof displayName !== 'string' ||
    !displayName.trim() ||
    displayName.length > 120 ||
    typeof handle !== 'string' ||
    !/^[a-z0-9_]{3,24}$/.test(handle) ||
    uid !== `driver_app_${handle}`
  ) return null;

  return { displayName, handle, avatarPath };
}
