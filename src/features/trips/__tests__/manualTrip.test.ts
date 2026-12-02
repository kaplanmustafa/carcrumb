import type { TripRecord } from '../../../../modules/carcrumb-detection';
import { defaultManualTrip, manualTripProblem, parseKm, willBeNewest } from '../manualTrip';

const MIN = 60_000;
const NOW = Date.UTC(2026, 10, 1, 12, 0);
const trip = (id: number, startMin: number, endMin: number | null): TripRecord =>
  ({
    id,
    startedAt: startMin * MIN,
    endedAt: endMin === null ? null : endMin * MIN,
    status: endMin === null ? 'open' : 'confirmed',
    distanceMeters: null,
    source: 'auto',
  }) as TripRecord;

describe('parseKm', () => {
  it('empty is "no distance"; comma or dot decimals; km → m', () => {
    expect(parseKm('')).toBeNull();
    expect(parseKm('  ')).toBeNull();
    expect(parseKm('12,5')).toBe(12_500);
    expect(parseKm('12.5')).toBe(12_500);
    expect(parseKm('0')).toBe(0);
  });

  it('rejects junk, negatives and more than 2000 km', () => {
    for (const t of ['abc', '-3', '1,2,3', '1e3', '2000.1', '12 km']) expect(parseKm(t)).toBe('invalid');
    expect(parseKm('2000')).toBe(2_000_000);
  });
});

describe('defaultManualTrip', () => {
  it('ends at the current minute, lasts 30 min', () => {
    const d = defaultManualTrip(NOW + 45_000);
    expect(d).toEqual({ startedAt: NOW - 30 * MIN, endedAt: NOW });
  });
});

describe('manualTripProblem', () => {
  const form = (startMin: number, endMin: number, km = '') => ({ startedAt: startMin * MIN, endedAt: endMin * MIN, km });
  const nowMin = NOW / MIN;

  it('a valid trip has no problem', () => {
    expect(manualTripProblem(form(nowMin - 60, nowMin - 30, '12,5'), [trip(1, 0, 10)], NOW)).toBeNull();
  });

  it('end must be after start, not in the future, at most 24 h', () => {
    expect(manualTripProblem(form(nowMin - 10, nowMin - 10), [], NOW)).toMatch(/sonra/);
    expect(manualTripProblem(form(nowMin - 10, nowMin + 5), [], NOW)).toMatch(/ileri/);
    expect(manualTripProblem(form(nowMin - 24 * 60 - 1, nowMin - 0), [], NOW)).toMatch(/24 saat/);
    expect(manualTripProblem(form(nowMin - 24 * 60, nowMin), [], NOW)).toBeNull();
  });

  it('bad distance text', () => {
    expect(manualTripProblem(form(nowMin - 60, nowMin - 30, 'x'), [], NOW)).toMatch(/km/);
  });

  it('not while a trip is running; never overlapping another trip; touching is fine', () => {
    expect(manualTripProblem(form(nowMin - 60, nowMin - 30), [trip(1, nowMin - 5, null)], NOW)).toMatch(/Süren/);
    const b = nowMin - 1000; // well after 2000, well before now
    expect(manualTripProblem(form(b + 100, b + 130), [trip(1, b + 120, b + 150)], NOW)).toMatch(/başka bir yolculuk/);
    expect(manualTripProblem(form(b + 100, b + 130), [trip(1, b + 90, b + 110)], NOW)).toMatch(/başka bir yolculuk/);
    expect(manualTripProblem(form(b + 100, b + 130), [trip(1, b + 105, b + 110)], NOW)).toMatch(/başka bir yolculuk/);
    expect(manualTripProblem(form(b + 100, b + 130), [trip(1, b + 130, b + 150), trip(2, b + 80, b + 100)], NOW)).toBeNull();
  });
});

describe('willBeNewest (mirrors native list placement)', () => {
  // listTrips order: newest first by list key.
  const listed = [trip(3, 300, 310), trip(2, 200, 210), trip(1, 100, 110)];

  it('no trips yet → newest', () => expect(willBeNewest([], 50 * MIN)).toBe(true));
  it('after the newest trip → newest', () => expect(willBeNewest(listed, 400 * MIN)).toBe(true));
  it('between older trips → not newest', () => expect(willBeNewest(listed, 250 * MIN)).toBe(false));
  it('before every trip → not newest', () => expect(willBeNewest(listed, 50 * MIN)).toBe(false));

  it('list order, not start order, decides (a split part listed first)', () => {
    // id 9 is listed newest but starts before id 3: a trip after id 3 follows id 3, not the newest.
    expect(willBeNewest([trip(9, 250, 260), ...listed], 350 * MIN)).toBe(false);
  });
});
