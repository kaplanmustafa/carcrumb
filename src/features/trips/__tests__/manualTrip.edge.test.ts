/**
 * QA (PR #6): edge cases of the hand-added trip form, checked against the native rules in
 * ManualEdits.validateManualTrip / overlaps (the store has the last word; the UI should not
 * offer "Kaydet" for a form the store then refuses with a generic message).
 */
import type { TripRecord } from '../../../../modules/carcrumb-detection';
import { defaultManualTrip, manualTripProblem, parseKm, willBeNewest } from '../manualTrip';

const MIN = 60_000;
const H = 60 * MIN;
const NOW = Date.UTC(2026, 11, 2, 12, 0);
const trip = (id: number, start: number, end: number | null, over: Partial<TripRecord> = {}): TripRecord =>
  ({
    id,
    startedAt: start,
    endedAt: end,
    status: end === null ? 'open' : 'confirmed',
    distanceMeters: null,
    source: 'auto',
    ...over,
  }) as TripRecord;
const form = (startedAt: number, endedAt: number, km = '') => ({ startedAt, endedAt, km });

describe('manualTripProblem boundaries (same as native)', () => {
  it('24 h exactly is fine, 1 ms more is not', () => {
    expect(manualTripProblem(form(NOW - 24 * H, NOW), [], NOW)).toBeNull();
    expect(manualTripProblem(form(NOW - 24 * H - 1, NOW), [], NOW)).toMatch(/24 saat/);
  });

  it('end up to now + 60 s is fine (native futureTolerance), 1 ms more is not', () => {
    expect(manualTripProblem(form(NOW - H, NOW + 60_000), [], NOW)).toBeNull();
    expect(manualTripProblem(form(NOW - H, NOW + 60_001), [], NOW)).toMatch(/ileri/);
  });

  it('a trip that exactly fills the gap between two trips (touching both ends) is fine', () => {
    const trips = [trip(2, NOW - 2 * H, NOW - H), trip(1, NOW - 4 * H, NOW - 3 * H)];
    expect(manualTripProblem(form(NOW - 3 * H, NOW - 2 * H), trips, NOW)).toBeNull();
    // 1 ms into either neighbour overlaps.
    expect(manualTripProblem(form(NOW - 3 * H - 1, NOW - 2 * H), trips, NOW)).toMatch(/başka/);
    expect(manualTripProblem(form(NOW - 3 * H, NOW - 2 * H + 1), trips, NOW)).toMatch(/başka/);
  });

  it('a new trip fully containing an existing one overlaps', () => {
    expect(manualTripProblem(form(NOW - 5 * H, NOW - H), [trip(1, NOW - 3 * H, NOW - 2 * H)], NOW)).toMatch(/başka/);
  });

  it('manual and uncertain trips are overlap targets too', () => {
    const trips = [
      trip(1, NOW - 3 * H, NOW - 2 * H, { source: 'manual' }),
      trip(2, NOW - 5 * H, NOW - 4 * H, { status: 'uncertain' }),
    ];
    expect(manualTripProblem(form(NOW - 150 * MIN, NOW - 100 * MIN), trips, NOW)).toMatch(/başka/);
    expect(manualTripProblem(form(NOW - 270 * MIN, NOW - 250 * MIN), trips, NOW)).toMatch(/başka/);
  });

  it('checks in native order: time first, then distance, then open trip', () => {
    const open = [trip(1, NOW - 10 * MIN, null)];
    expect(manualTripProblem(form(NOW, NOW - MIN, 'x'), open, NOW)).toMatch(/sonra/);
    expect(manualTripProblem(form(NOW - H, NOW - 30 * MIN, 'x'), open, NOW)).toMatch(/km/);
    expect(manualTripProblem(form(NOW - 20 * MIN, NOW - 5 * MIN), open, NOW)).toMatch(/Süren/);
  });

  // Regression (found in QA): native refuses a start before 1 Jan 2000 UTC
  // (earliestManualTripStart, ERR_INVALID_TIME); the form must say so instead of offering "Kaydet".
  it('a start before 2000 is refused by the form, like the store does', () => {
    const start = Date.UTC(1999, 11, 31, 23, 0);
    expect(manualTripProblem(form(start, start + 30 * MIN), [], NOW)).not.toBeNull();
  });

  it('a start exactly at 1 Jan 2000 UTC is fine on both sides', () => {
    const start = Date.UTC(2000, 0, 1);
    expect(manualTripProblem(form(start, start + 30 * MIN), [], NOW)).toBeNull();
  });

  it('non-finite times never pass (NaN from a broken picker)', () => {
    expect(manualTripProblem(form(NaN, NOW), [], NOW)).not.toBeNull();
    expect(manualTripProblem(form(NOW - H, NaN), [], NOW)).not.toBeNull();
  });
});

describe('parseKm edge cases', () => {
  it('trailing / leading separators, signs and other scripts are invalid', () => {
    for (const t of ['12,', ',5', '.5', '12.', '+5', '1 000', '١٢٫', '٫٥', '१२', 'Infinity', 'NaN']) {
      expect(parseKm(t)).toBe('invalid');
    }
  });

  it('surrounding spaces, leading zeros and many decimals are fine', () => {
    expect(parseKm(' 12,5 ')).toBe(12_500);
    expect(parseKm('007')).toBe(7_000);
    expect(parseKm('0,001')).toBe(1);
    expect(parseKm('2000,0')).toBe(2_000_000);
  });

  it('Arabic-Indic and Persian digits and the Arabic decimal separator (decimal pad in Arabic regions)', () => {
    expect(parseKm('١٢')).toBe(12_000);
    expect(parseKm('١٢٫٥')).toBe(12_500);
    expect(parseKm('12٫5')).toBe(12_500);
    expect(parseKm('۱۲٫۵')).toBe(12_500);
    expect(parseKm('٢٠٠٠')).toBe(2_000_000);
    expect(parseKm('٢٠٠١')).toBe('invalid');
  });

  it('huge digit strings are invalid, not Infinity', () => {
    expect(parseKm('9'.repeat(400))).toBe('invalid');
  });

  // Documented behaviour, not a decision: "1.250" (Turkish thousands separator) is read as
  // 1.25 km, not 1250 km. The tr_TR decimal pad offers "," only, so this needs a paste.
  it('"1.250" is 1.25 km (a dot is always a decimal point)', () => {
    expect(parseKm('1.250')).toBe(1_250);
  });

  it('1-3 decimals give whole metres within float noise', () => {
    for (const [t, m] of [['12,3', 12_300], ['0,1', 100], ['1,005', 1_005], ['999,999', 999_999]] as const) {
      expect(parseKm(t)).toBeCloseTo(m, 6);
    }
  });
});

describe('defaultManualTrip', () => {
  it('is valid right away, also exactly on a minute boundary', () => {
    for (const now of [NOW, NOW + 59_999]) {
      const d = defaultManualTrip(now);
      expect(manualTripProblem({ ...d, km: '' }, [], now)).toBeNull();
    }
  });

  it('is timezone independent (UTC ms floored to the minute)', () => {
    // DST fall-back night in Europe (25 Oct 2026, 01:00 UTC): still exactly 30 min.
    const d = defaultManualTrip(Date.UTC(2026, 9, 25, 1, 10, 30));
    expect(d.endedAt - d.startedAt).toBe(30 * MIN);
    expect(d.endedAt % MIN).toBe(0);
  });

  it('24 h is absolute time: wall-clock 23:30 to 23:30 across a DST fall-back (25 h) is refused', () => {
    // Europe/Berlin 24 Oct 2026 23:30 CEST (21:30 UTC) to 25 Oct 2026 23:30 CET (22:30 UTC).
    const start = Date.UTC(2026, 9, 24, 21, 30);
    const end = Date.UTC(2026, 9, 25, 22, 30);
    expect(manualTripProblem(form(start, end), [], NOW)).toMatch(/24 saat/);
  });
});

describe('willBeNewest edge cases', () => {
  it('a newest trip that is manual counts like any other', () => {
    const listed = [trip(9, NOW - H, NOW - 30 * MIN, { source: 'manual' }), trip(3, NOW - 3 * H, NOW - 2 * H)];
    expect(willBeNewest(listed, NOW - 20 * MIN)).toBe(true);
    expect(willBeNewest(listed, NOW - 90 * MIN)).toBe(false);
  });

  it('touching the newest trip (start == its end) is newest', () => {
    expect(willBeNewest([trip(3, NOW - 2 * H, NOW - H)], NOW - H)).toBe(true);
  });

  it('split part listed right after its original, another trip on top', () => {
    // 5 split into 5 (start -200) and 8 (start -170, listed after 5); 6 (start -100) is newest.
    const listed = [
      trip(6, NOW - 100 * MIN, NOW - 90 * MIN),
      trip(8, NOW - 170 * MIN, NOW - 160 * MIN),
      trip(5, NOW - 200 * MIN, NOW - 170 * MIN),
    ];
    expect(willBeNewest(listed, NOW - 150 * MIN)).toBe(false);
    expect(willBeNewest(listed, NOW - 80 * MIN)).toBe(true);
  });
});
