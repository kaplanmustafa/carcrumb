/** Park note rules: page value, one-line text, length in code points, rejection texts. */
import { NOTE_MAX_LENGTH, normalizeNote, noteErrorMessage, noteProblem, parkNoteIdFromValue, parkNoteValue, tripNoteIdFromValue, tripNoteValue } from '../note';

jest.mock('expo', () => ({ requireNativeModule: () => ({}), NativeModule: class {} }));

it('has the same limit as the native contract', () => {
  expect(NOTE_MAX_LENGTH).toBe(jest.requireActual('../../../../modules/carcrumb-detection/src/CarCrumbDetection.types').PARKING_NOTE_MAX_LENGTH);
});

it('page value: round trip, nothing else matches', () => {
  expect(parkNoteIdFromValue(parkNoteValue(12))).toBe(12);
  for (const v of ['parknote', 'parknote:', 'parknote:x', 'trip:12', 'xparknote:1', 'parknote-trip:1']) expect(parkNoteIdFromValue(v)).toBeNull();
});

it('trip note page value: round trip, apart from the park one', () => {
  expect(tripNoteIdFromValue(tripNoteValue(9))).toBe(9);
  for (const v of ['parknote:9', 'parknote-trip:', 'trip:9']) expect(tripNoteIdFromValue(v)).toBeNull();
});

it('stores one trimmed line; blank removes the note', () => {
  expect(normalizeNote('  B2,\n mavi kolon \r\n')).toBe('B2,  mavi kolon');
  expect(normalizeNote(' \n ')).toBeNull();
  expect(normalizeNote('')).toBeNull();
});

it('counts code points after trimming', () => {
  expect(noteProblem('x'.repeat(80) + '  ')).toBeNull();
  expect(noteProblem('🅿'.repeat(80))).toBeNull();
  expect(noteProblem('x'.repeat(81))).toBe('Not en çok 80 karakter olabilir.');
});

it('rejections: own text per cause, never the raw error', () => {
  expect(noteErrorMessage({ code: 'ERR_PARKING_NOT_FOUND' })).toBe('Bu park artık kayıtlı değil.');
  expect(noteErrorMessage({ code: 'ERR_PARKING_NOT_FOUND' }, true)).toBe('Araç şu an park edilmiyor. Park edince tekrar dene.');
  expect(noteErrorMessage({ code: 'ERR_STORE_UNAVAILABLE' })).toContain('kilidi');
  expect(noteErrorMessage(new Error('B2 mavi kolon'))).toBe('Bir sorun oluştu, sonra tekrar dene.');
});
