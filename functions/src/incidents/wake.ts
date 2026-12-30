import { FieldValue } from 'firebase-admin/firestore';
import { db } from '../firebase';

// A signal only. Never publish coordinates, identity or an incident payload.
// Readers must still use the authenticated, bounded nearby query.
export function wakeMap(writer: {
  set(ref: FirebaseFirestore.DocumentReference, data: FirebaseFirestore.DocumentData): unknown;
}) {
  writer.set(db.doc('mapSignals/incidents'), { changedAt: FieldValue.serverTimestamp() });
}
