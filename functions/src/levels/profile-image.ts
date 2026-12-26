import type { Storage } from 'firebase-admin/storage';

export function isProfileImagePath(uid: string, value: unknown): value is string {
  const prefix = `profileImages/${uid}/`;
  return typeof value === 'string' && value.startsWith(prefix) && value.length > prefix.length;
}

export async function hasStoredProfileImage(
  bucket: ReturnType<Storage['bucket']>,
  path: string,
): Promise<boolean> {
  try {
    const [metadata] = await bucket.file(path).getMetadata();
    const size = Number(metadata.size);
    return metadata.contentType?.startsWith('image/') === true && size > 0 && size <= 5 * 1024 * 1024;
  } catch (error) {
    if (typeof error === 'object' && error !== null && 'code' in error && error.code === 404) {
      return false;
    }
    throw error;
  }
}
