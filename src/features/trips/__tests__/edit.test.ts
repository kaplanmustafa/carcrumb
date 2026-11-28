import type { RoutePoint, TripRecord } from '../../../../modules/carcrumb-detection';
import { canEdit, haversine, nextTrip, pathLength, splitPreview, splitRange } from '../edit';

const MIN = 60_000;
const trip = (id: number, startMin: number, endMin: number | null, over: Partial<TripRecord> = {}): TripRecord => ({
  id,
  startedAt: startMin * MIN,
  endedAt: endMin === null ? null : endMin * MIN,
  status: endMin === null ? 'open' : 'confirmed',
  distanceMeters: 1000,
  ...over,
});

// 5 points ~1.11 km apart going north inside the synthetic box, one per minute from t=10 min.
const route: RoutePoint[] = Array.from({ length: 5 }, (_, i) => ({
  latitude: 41.0 + i * 0.01,
  longitude: -40.0,
  timestamp: (10 + i) * MIN,
}));

describe('canEdit', () => {
  it('only closed trips can be edited', () => {
    expect(canEdit(trip(1, 0, 10))).toBe(true);
    expect(canEdit(trip(1, 0, null))).toBe(false);
  });
});

describe('nextTrip (merge target)', () => {
  const a = trip(1, 0, 10);
  const b = trip(2, 15, 30);
  const c = trip(3, 40, 50);

  it('is the next closed trip by start time, whatever the input order', () => {
    expect(nextTrip([c, a, b], a)?.id).toBe(2);
    expect(nextTrip([c, a, b], b)?.id).toBe(3);
  });

  it('none after the last trip', () => expect(nextTrip([a, b, c], c)).toBeNull());

  it('never merges into a running trip', () => {
    expect(nextTrip([a, trip(2, 15, null)], a)).toBeNull();
  });
});

describe('splitRange / splitPreview', () => {
  const t = trip(7, 10, 14);

  it('only inner points are split points; short routes cannot be split', () => {
    expect(splitRange(route)).toEqual({ min: 1, max: 3 });
    expect(splitRange(route.slice(0, 2))).toBeNull();
    expect(splitPreview(t, route, 0)).toBeNull();
    expect(splitPreview(t, route, 4)).toBeNull();
  });

  it('splits at the point time; parts share the point, distances add up to the whole', () => {
    const [first, second] = splitPreview(t, route, 1)!;
    expect(first).toMatchObject({ startedAt: t.startedAt, endedAt: 11 * MIN });
    expect(second).toMatchObject({ startedAt: 11 * MIN, endedAt: t.endedAt });
    expect(first.distanceMeters + second.distanceMeters).toBeCloseTo(pathLength(route), 6);
    expect(first.distanceMeters).toBeCloseTo(haversine(route[0], route[1]), 6);
  });

  it('cannot split a running trip', () => expect(splitPreview(trip(7, 10, null), route, 2)).toBeNull());
});

describe('haversine', () => {
  it('0.01° of latitude is about 1112 m', () => {
    expect(haversine(route[0], route[1])).toBeCloseTo(1111.95, 0);
  });
});
