/** "Otopark notu" (DECISIONS): page value, length rule and rejection text. Pure. */
import type { DetectionStateName } from '../../../modules/carcrumb-detection';
import { t } from '../../i18n';
import { errorCodeOf } from '../trips/editErrors';

/**
 * Same as PARKING_NOTE_MAX_LENGTH of the native module, whose index cannot be imported here
 * (it loads the module); a test compares them.
 */
export const NOTE_MAX_LENGTH = 80;

/** The page edits the note of this park, not of whichever is newest when it is saved. */
export const parkNoteValue = (parkingId: number) => `parknote:${parkingId}`;
export const parkNoteIdFromValue = (value: string): number | null => {
  const m = /^parknote:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};

/**
 * A trip is in progress or its park is not decided yet, so the stored park is still the previous
 * one: a note written now would go to the wrong park. Not MAYBE_DRIVING: the car may not have moved.
 */
export const noteLocked = (state: DetectionStateName) => state === 'DRIVING' || state === 'MAYBE_PARKED';

/** What is stored: one line without surrounding spaces; null removes the note. */
export function normalizeNote(text: string): string | null {
  return text.replace(/[\r\n\u2028\u2029]+/g, ' ').trim() || null;
}

/** Why the text cannot be saved, or null. Counted in code points like the native check. */
export function noteProblem(text: string): string | null {
  const length = [...(normalizeNote(text) ?? '')].length;
  return length > NOTE_MAX_LENGTH ? t('parkNote.tooLong', { max: NOTE_MAX_LENGTH }) : null;
}

/** User text for a rejection of setParkingNote; never the raw error (it could hold the note). */
export function noteErrorMessage(e: unknown): string {
  const code = errorCodeOf(e);
  if (code === 'ERR_STORE_UNAVAILABLE') return t('common.retryUnlocked');
  return code === 'ERR_PARKING_NOT_FOUND' ? t('parkNote.gone') : t('common.tryLater');
}
