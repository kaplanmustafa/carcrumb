import type { TripRecord } from '../../../../modules/carcrumb-detection';
import { cameraForRoute } from '../camera';
import { setLocale } from '../../../i18n';
import { formatDateTime, formatDistance, formatDuration, formatTime, formatWhen, sortTripsForHistory, tripSummary } from '../format';
import { tripIdFromValue, tripValue } from '../TripScreens';

const MIN = 60_000;
const trip = (over: Partial<TripRecord>): TripRecord => ({
  id: 1,
  startedAt: 0,
  endedAt: 23 * MIN,
  status: 'confirmed',
  distanceMeters: 12_400,
  pendingParkNote: null,
  source: 'auto',
  ...over,
});

describe('formatDuration', () => {
  it.each([
    [10_000, '1 dk'],
    [23 * MIN, '23 dk'],
    [60 * MIN, '1 sa'],
    [65 * MIN, '1 sa 5 dk'],
    [119.6 * MIN, '2 sa'],
  ])('%d ms → %s', (ms, text) => expect(formatDuration(ms)).toBe(text));
});

describe('formatDistance', () => {
  it.each([
    [0, '0 m'],
    [849, '850 m'],
    [12_400, '12,4 km'],
    [99_960, '100,0 km'],
    [125_400, '125 km'],
  ])('%d m → %s', (m, text) => expect(formatDistance(m)).toBe(text));
});

describe('tripSummary', () => {
  it('shows duration and distance', () => expect(tripSummary(trip({}))).toBe('23 dk · 12,4 km'));
  it('omits unknown distance', () => expect(tripSummary(trip({ distanceMeters: null }))).toBe('23 dk'));
  it('open trips say so', () => expect(tripSummary(trip({ endedAt: null, status: 'open' }))).toBe('Devam ediyor'));
});

describe('sortTripsForHistory', () => {
  it('orders by real start time, newest first, not by write order (clock-independent ids)', () => {
    const sorted = sortTripsForHistory([trip({ id: 3, startedAt: 10 }), trip({ id: 1, startedAt: 30 }), trip({ id: 2, startedAt: 20 })]);
    expect(sorted.map((t) => t.id)).toEqual([1, 2, 3]);
  });
});

describe('trip navigation values', () => {
  it('round-trips ids and rejects anything else', () => {
    expect(tripIdFromValue(tripValue(42))).toBe(42);
    expect(tripIdFromValue('history')).toBeNull();
    expect(tripIdFromValue('trip:')).toBeNull();
    expect(tripIdFromValue('trip:1x')).toBeNull();
  });
});

describe('cameraForRoute', () => {
  it.each([
    ['north-south', 0.0221, 0.0153],
    ['east-west', 0.004, 0.05],
  ])('%s: the whole route fits a 360 x 320 pt map, with room for the pins', (_name, lat, lon) => {
    const cam = cameraForRoute([
      { latitude: 41.0, longitude: -40.0 },
      { latitude: 41.0 + lat, longitude: -40.0 + lon },
    ])!;
    const pointsPerLon = 360 / (360 / 2 ** cam.zoom);
    const width = lon * pointsPerLon;
    const height = (lat * pointsPerLon) / Math.cos((41 * Math.PI) / 180);
    expect(width).toBeLessThan(360 * 0.75);
    expect(height).toBeLessThan(320 * 0.75);
    expect(Math.max(width / 360, height / 320)).toBeGreaterThan(0.6); // not needlessly far away
  });

  it('returns null without valid points', () => {
    expect(cameraForRoute([])).toBeNull();
    expect(cameraForRoute([{ latitude: Number.NaN, longitude: 0 }])).toBeNull();
  });

  it('centres on the bounding box', () => {
    const cam = cameraForRoute([
      { latitude: 41.0, longitude: -40.02 },
      { latitude: 41.02, longitude: -40.0 },
    ]);
    expect(cam?.coordinates.latitude).toBeCloseTo(41.01, 6);
    expect(cam?.coordinates.longitude).toBeCloseTo(-40.01, 6);
  });

  it('zooms out for longer routes and stays within limits', () => {
    const short = cameraForRoute([
      { latitude: 41.0, longitude: -40.0 },
      { latitude: 41.01, longitude: -40.0 },
    ])!;
    const long = cameraForRoute([
      { latitude: 41.0, longitude: -40.0 },
      { latitude: 41.09, longitude: -40.0 },
    ])!;
    expect(long.zoom).toBeLessThan(short.zoom);
    expect(short.zoom).toBeLessThanOrEqual(17);
    expect(cameraForRoute([{ latitude: 41.0, longitude: -40.0 }])!.zoom).toBeLessThanOrEqual(17);
  });
});

describe.each([343, 360, 370, 400])('cameraForRoute on a %i x 320 pt map', (mapWidth) => {
  const mercator = (lat: number) => (Math.log(Math.tan(Math.PI / 4 + (lat * Math.PI) / 360)) * 180) / Math.PI;
  it.each([
    ['north-south', 41, 0.0221, 0],
    ['east-west', 41, 0, 0.05],
    ['diagonal', 41, 0.05, 0.07],
    ['very short', 41, 0.00005, 0],
    ['near the equator', 0, 0.1, 0.1],
    ['far north', 69, 0.1, 0.1],
  ])('%s: both ends are inside, with room for the pins', (_name, lat, dLat, dLon) => {
    const ends = [
      { latitude: lat, longitude: -40 },
      { latitude: lat + dLat, longitude: -40 + dLon },
    ];
    const cam = cameraForRoute(ends)!;
    const pointsPerLon = mapWidth / (360 / 2 ** cam.zoom);
    for (const end of ends) {
      const x = Math.abs(end.longitude - cam.coordinates.longitude) * pointsPerLon;
      const y = Math.abs(mercator(end.latitude) - mercator(cam.coordinates.latitude)) * pointsPerLon;
      expect(mapWidth / 2 - x).toBeGreaterThan(35);
      expect(160 - y).toBeGreaterThan(35);
    }
  });
});

describe('12/24-hour setting', () => {
  afterEach(() => {
    jest.restoreAllMocks();
    setLocale('tr', 'tr-TR');
  });

  // Node formats both options the same way; Hermes on iOS does not. So check what is asked for.
  it.each([
    [true, 'h23'],
    [false, 'h12'],
  ])('24-hour %s asks Intl for hourCycle %s and never hour12', (clock24, hourCycle) => {
    const spy = jest.spyOn(Intl, 'DateTimeFormat');
    setLocale('en', clock24 ? 'en-NZ' : 'en-IE', clock24); // tags not cached by other tests
    formatTime(0);
    formatDateTime(0);
    expect(spy).toHaveBeenCalledTimes(2);
    for (const [, options] of spy.mock.calls) {
      expect(options).toMatchObject({ hourCycle });
      expect(options).not.toHaveProperty('hour12');
    }
  });

  it('shows midnight as 00:05 and noon as 12:05', () => {
    const at = (h: number) => new Date(2026, 0, 5, h, 5).getTime();
    setLocale('en', 'en-US', true);
    expect(formatTime(at(0))).toBe('00:05');
    setLocale('de', 'de-DE', false);
    expect(formatTime(at(12))).toContain('12:05');
  });
});

describe('formatWhen', () => {
  const at = (y: number, m: number, d: number, h: number, min = 0) => new Date(y, m, d, h, min).getTime();
  const now = at(2026, 11, 1, 0, 30);

  it('names today and yesterday, by calendar day (also over a month change)', () => {
    expect(formatWhen(at(2026, 11, 1, 0, 5), now)).toBe('Bugün 00:05');
    expect(formatWhen(at(2026, 10, 30, 23, 50), now)).toBe('Dün 23:50');
  });

  it('older days and the future get the date', () => {
    for (const ms of [at(2026, 10, 29, 23, 59), at(2026, 11, 2, 0, 5)]) expect(formatWhen(ms, now)).toBe(formatDateTime(ms));
  });
});
