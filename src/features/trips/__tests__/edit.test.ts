import type { RoutePoint, TripRecord } from '../../../../modules/carcrumb-detection';
import { canEdit, haversine, nextTrip, pathLength, splitPreview, splitRange } from '../edit';

const MIN = 60_000;
const trip = (id: number, startMin: number, endMin: number | null, over: Partial<TripRecord> = {}): TripRecord => ({
  id,
  startedAt: startMin * MIN,
  endedAt: endMin === null ? null : endMin * MIN,
  status: endMin === null ? 'open' : 'confirmed',
  distanceMeters: 1000,
  pendingParkNote: null,
  source: 'auto',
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

describe('nextTrip (merge target, store list order)', () => {
  const a = trip(1, 0, 10);
  const b = trip(2, 15, 30);
  const c = trip(3, 40, 50);

  it('is the trip listed right above, as the store lists them (newest first)', () => {
    expect(nextTrip([c, b, a], a)?.id).toBe(2);
    expect(nextTrip([c, b, a], b)?.id).toBe(3);
  });

  it('follows list order, not start time (a split part keeps its list place)', () => {
    // b listed above c although it starts earlier: the store merges c with b.
    expect(nextTrip([b, c, a], c)?.id).toBe(2);
  });

  it('none for the newest trip or an unknown trip', () => {
    expect(nextTrip([c, b, a], c)).toBeNull();
    expect(nextTrip([c, b], a)).toBeNull();
  });

  it('never merges into a running trip', () => {
    expect(nextTrip([trip(2, 15, null), a], a)).toBeNull();
  });

  it('never merges a hand-added trip, in either direction', () => {
    const m = trip(4, 60, 70, { source: 'manual' });
    expect(nextTrip([m, c], c)).toBeNull();
    expect(nextTrip([c, m], m)).toBeNull();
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
    // Stored 1000 m < polyline (~4.4 km): the polyline is the total, as native closing does.
    const [first, second] = splitPreview(t, route, 1)!;
    expect(first).toMatchObject({ startedAt: t.startedAt, endedAt: 11 * MIN });
    expect(second).toMatchObject({ startedAt: 11 * MIN, endedAt: t.endedAt });
    expect(first.distanceMeters + second.distanceMeters).toBeCloseTo(pathLength(route), 6);
    expect(first.distanceMeters).toBeCloseTo(haversine(route[0], route[1]), 6);
  });

  it('a larger stored total is shared in proportion to the parts', () => {
    const total = pathLength(route) * 2;
    const [first, second] = splitPreview({ ...t, distanceMeters: total }, route, 1)!;
    expect(first.distanceMeters + second.distanceMeters).toBeCloseTo(total, 6);
    expect(first.distanceMeters).toBeCloseTo(2 * haversine(route[0], route[1]), 6);
  });

  it('the split time is clamped into the trip (clock jumps)', () => {
    const early = route.map((p, i) => (i === 2 ? { ...p, timestamp: 0 } : p));
    expect(splitPreview(t, early, 2)![0].endedAt).toBe(t.startedAt);
    const late = route.map((p, i) => (i === 2 ? { ...p, timestamp: 99 * MIN } : p));
    expect(splitPreview(t, late, 2)![1].startedAt).toBe(t.endedAt);
  });

  it('cannot split a running trip', () => expect(splitPreview(trip(7, 10, null), route, 2)).toBeNull());
});

describe('haversine', () => {
  it('0.01° of latitude is about 1112 m', () => {
    expect(haversine(route[0], route[1])).toBeCloseTo(1111.95, 0);
  });
});
