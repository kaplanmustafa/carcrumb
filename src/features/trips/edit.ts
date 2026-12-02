/**
 * Pure helpers for manual trip corrections (DECISIONS "Manuel düzeltmeler").
 * The native module does the real work; these only decide what the UI offers and preview it.
 */
import type { RoutePoint, TripRecord } from '../../../modules/carcrumb-detection';

/** Open (still running) trips are never edited. */
export const canEdit = (trip: TripRecord): boolean => trip.endedAt !== null && trip.status !== 'open';

/**
 * The trip a "merge with next" would join: the one listed right above `trip` in the store's
 * list order (`listed` is `listTrips` output, newest first, unsorted). The store checks
 * adjacency by the same order, so the UI never offers a merge the store rejects. A running
 * trip is never a merge target.
 */
export function nextTrip(listed: readonly TripRecord[], trip: TripRecord): TripRecord | null {
  const i = listed.findIndex((t) => t.id === trip.id);
  const candidate = i > 0 ? listed[i - 1] : undefined;
  // Hand-added trips are never merged (DECISIONS "Konumsuz mod araçları").
  return candidate && canEdit(candidate) && candidate.source !== 'manual' && trip.source !== 'manual' ? candidate : null;
}

const EARTH = 6_371_000;
const rad = (d: number) => (d * Math.PI) / 180;

/** Haversine (m), the same formula as the native side. */
export function haversine(a: { latitude: number; longitude: number }, b: { latitude: number; longitude: number }): number {
  const h =
    Math.sin(rad(b.latitude - a.latitude) / 2) ** 2 +
    Math.cos(rad(a.latitude)) * Math.cos(rad(b.latitude)) * Math.sin(rad(b.longitude - a.longitude) / 2) ** 2;
  return 2 * EARTH * Math.asin(Math.min(1, Math.sqrt(h)));
}

export function pathLength(points: readonly { latitude: number; longitude: number }[]): number {
  let total = 0;
  for (let i = 1; i < points.length; i++) total += haversine(points[i - 1], points[i]);
  return total;
}

export type SplitPart = {
  startedAt: number;
  endedAt: number;
  distanceMeters: number;
};

/** Valid split positions are the inner route points (never the first or the last). */
export const splitRange = (route: readonly RoutePoint[]): { min: number; max: number } | null =>
  route.length >= 3 ? { min: 1, max: route.length - 2 } : null;

/**
 * What splitting `trip` at route index `index` would produce; mirrors native
 * `ManualEdits.splitPlan`. The split moment is the point's time clamped into the trip's
 * [start, end]. The stored total (at least the polyline length) is shared between the parts
 * in proportion to their polylines, so the two always add up to the total.
 */
export function splitPreview(trip: TripRecord, route: readonly RoutePoint[], index: number): [SplitPart, SplitPart] | null {
  const range = splitRange(route);
  if (!range || !canEdit(trip) || trip.endedAt === null || index < range.min || index > range.max) return null;
  const end = Math.max(trip.endedAt, trip.startedAt);
  const at = Math.min(Math.max(route[index].timestamp, trip.startedAt), end);
  const first = pathLength(route.slice(0, index + 1));
  const second = pathLength(route.slice(index));
  const total = Math.max(trip.distanceMeters ?? 0, first + second);
  const firstDistance = first + second > 0 ? (total * first) / (first + second) : total / 2;
  return [
    { startedAt: trip.startedAt, endedAt: at, distanceMeters: firstDistance },
    {
      startedAt: at,
      endedAt: trip.endedAt,
      distanceMeters: Math.max(0, total - firstDistance),
    },
  ];
}
