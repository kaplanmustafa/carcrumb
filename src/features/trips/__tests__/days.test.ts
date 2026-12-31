import type { TripRecord } from '../../../../modules/carcrumb-detection';
import { setLocale } from '../../../i18n';
import { groupByDay, HISTORY_LIMIT } from '../days';
import { formatAgo, formatDay, formatWhen } from '../format';

const MIN = 60_000;
const HOUR = 60 * MIN;
const at = (d: number, h: number, min = 0, y = 2026) => new Date(y, 11, d, h, min).getTime();
let nextId = 1;
const trip = (startedAt: number, over: Partial<TripRecord> = {}): TripRecord => ({
  id: nextId++,
  startedAt,
  endedAt: startedAt + 20 * MIN,
  status: 'confirmed',
  distanceMeters: 10_000,
  pendingParkNote: null,
  source: 'auto',
  ...over,
});

afterEach(() => setLocale('tr', 'tr-TR'));

describe('groupByDay', () => {
  it('groups by the local day a trip started on, keeping the order', () => {
    const late = trip(at(28, 23, 50)); // ends on the 29th
    const trips = [trip(at(29, 9)), trip(at(29, 0, 5)), late, trip(at(28, 8))];
    const days = groupByDay(trips);
    expect(days.map((d) => d.trips.map((x) => x.id))).toEqual([trips.slice(0, 2), trips.slice(2)].map((g) => g.map((x) => x.id)));
    expect(days.map((d) => d.day)).toEqual([at(29, 0), at(28, 0)]);
    expect(groupByDay([])).toEqual([]);
  });

  it('total: only confirmed, finished trips count', () => {
    const others = [
      trip(at(29, 12), { status: 'uncertain' }),
      trip(at(29, 11), { status: 'recovered', distanceMeters: null }),
      trip(at(29, 10), { status: 'open', endedAt: null }),
    ];
    expect(groupByDay(others)[0].total).toBeUndefined();
    expect(groupByDay([...others, trip(at(29, 9)), trip(at(29, 8))])[0].total).toBe('40 dk · 20,0 km');
  });

  it('total: no distance when one trip has none (the sum would be too low)', () => {
    expect(groupByDay([trip(at(29, 9)), trip(at(29, 8), { distanceMeters: null, source: 'manual' })])[0].total).toBe('40 dk');
  });

  it('total: a trip that ends before it starts (clock set back) takes nothing away', () => {
    const odd = trip(at(29, 9), { endedAt: at(29, 8, 50) });
    expect(groupByDay([odd, trip(at(29, 8))])[0].total).toBe('20 dk · 20,0 km');
  });

  it('a full list: the oldest day may be cut off, so it has no total', () => {
    const trips = [trip(at(29, 9)), ...Array.from({ length: HISTORY_LIMIT - 1 }, () => trip(at(28, 9)))];
    expect(groupByDay(trips).map((d) => d.total !== undefined)).toEqual([true, false]);
    expect(groupByDay(trips.slice(0, -1)).map((d) => d.total !== undefined)).toEqual([true, true]);
  });
});

describe('formatDay', () => {
  const now = at(29, 0, 30);
  it.each([
    [at(29, 0), 'Bugün'],
    [at(28, 0), 'Dün'],
    [at(26, 12), '26 Aralık'],
    [at(26, 12, 0, 2025), '26 Aralık 2025'],
  ])('%d → %s', (ms, text) => expect(formatDay(ms, now)).toBe(text));
});

it('formatDay over New Year', () => {
  const newYear = new Date(2027, 0, 1, 0, 30).getTime();
  expect(formatDay(at(31, 23), newYear)).toBe('Dün');
  expect(formatDay(at(30, 12), newYear)).toBe('30 Aralık 2026');
});

describe('formatAgo', () => {
  const now = at(29, 16, 40);
  it.each([
    [-59_000, 'Az önce · 16:40'],
    [0, 'Az önce · 16:40'],
    [59_999, 'Az önce · 16:39'],
    [MIN, '1 dk önce · 16:39'],
    [HOUR - 1, '59 dk önce · 15:40'],
    [HOUR, '1 saat önce · 15:40'],
    [2 * HOUR + 8 * MIN, '2 saat önce · 14:32'],
    [12 * HOUR - 1, '11 saat önce · 04:40'],
  ])('%d ms ago → %s', (age, text) => expect(formatAgo(now - age, now)).toBe(text));

  it('older than 12 hours, or in the future (clock changed): the day instead', () => {
    for (const ms of [now - 12 * HOUR, now - 30 * HOUR, now + MIN]) expect(formatAgo(ms, now)).toBe(formatWhen(ms, now));
  });

  it('plural forms', () => {
    setLocale('en', 'en-GB');
    expect(formatAgo(now - HOUR, now)).toBe('1 hour ago · 15:40');
    expect(formatAgo(now - 2 * HOUR, now)).toBe('2 hours ago · 14:40');
    setLocale('ar', 'ar-AE');
    expect(formatAgo(now - 2 * HOUR, now)).toMatch(/^قبل ساعتين · /);
  });
});
