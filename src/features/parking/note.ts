/** "Otopark notu" (DECISIONS): page value, length rule and rejection text. Pure. */
import type { DetectionStateName, ParkingRecord, TripRecord } from '../../../modules/carcrumb-detection';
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

/** The note of the park that is just being made: it is bound to the trip until the park is written. */
export const tripNoteValue = (tripId: number) => `parknote-trip:${tripId}`;
export const tripNoteIdFromValue = (value: string): number | null => {
  const m = /^parknote-trip:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};

type NoteData = { state: DetectionStateName; parking: ParkingRecord | null; recentParkings: ParkingRecord[]; trips: TripRecord[] };

/** The trip in progress while its park is being decided: a note can already be written for it. */
export const tripBeingParked = ({ state, trips }: Pick<NoteData, 'state' | 'trips'>): TripRecord | null =>
  (state === 'MAYBE_PARKED' && trips.find((trip) => trip.status === 'open')) || null;

/**
 * The note page `value` stands for, with its stored text; null: no note page, or its park is gone,
 * no longer current, or not coming (the drive went on). A trip's page stays open when its park is
 * written meanwhile, so nothing typed is lost.
 */
export function notePage(value: string, data: NoteData): { pending: boolean; note: string | null } | null {
  const parkingId = parkNoteIdFromValue(value);
  if (parkingId !== null) {
    return data.parking?.id === parkingId && !noteLocked(data.state) ? { pending: false, note: data.parking.note } : null;
  }
  const tripId = tripNoteIdFromValue(value);
  if (tripId === null) return null;
  const park = data.recentParkings.find((p) => p.tripId === tripId);
  if (park) return { pending: false, note: park.note };
  const trip = data.trips.find((x) => x.id === tripId && x.status === 'open');
  // The state is read a moment after the trips: PARKED with a still open trip is about to update.
  return trip && data.state !== 'DRIVING' && data.state !== 'MAYBE_DRIVING' ? { pending: true, note: trip.pendingParkNote } : null;
}
export const isNoteValue = (value: string) => parkNoteIdFromValue(value) !== null || tripNoteIdFromValue(value) !== null;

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
