/**
 * Pure helpers for manual trip corrections (DECISIONS "Manuel düzeltmeler").
 * The native module does the real work; these only decide what the UI offers and preview it.
 */
import type { RoutePoint, TripRecord } from '../../../modules/carcrumb-detection';

/** Open (still running) trips are never edited. */
export const canEdit = (trip: TripRecord): boolean => trip.endedAt !== null && trip.status !== 'open';

/**
 * The trip a "merge with next" would join: the next closed trip by start time, with no other
 * trip starting in between. `trips` may be in any order.
 */
export function nextTrip(trips: readonly TripRecord[], trip: TripRecord): TripRecord | null {
  const later = trips
    .filter((t) => t.id !== trip.id && t.startedAt >= (trip.endedAt ?? trip.startedAt))
    .sort((a, b) => a.startedAt - b.startedAt || a.id - b.id);
  const candidate = later[0];
  return candidate && canEdit(candidate) ? candidate : null;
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

export type SplitPart = { startedAt: number; endedAt: number; distanceMeters: number };

/** Valid split positions are the inner route points (never the first or the last). */
export const splitRange = (route: readonly RoutePoint[]): { min: number; max: number } | null =>
  route.length >= 3 ? { min: 1, max: route.length - 2 } : null;

/**
 * What splitting `trip` at route index `index` would produce. The split moment is the point's
 * timestamp; each part's distance is its own polyline (the point belongs to both).
 */
export function splitPreview(trip: TripRecord, route: readonly RoutePoint[], index: number): [SplitPart, SplitPart] | null {
  const range = splitRange(route);
  if (!range || trip.endedAt === null || index < range.min || index > range.max) return null;
  const at = route[index].timestamp;
  return [
    { startedAt: trip.startedAt, endedAt: at, distanceMeters: pathLength(route.slice(0, index + 1)) },
    { startedAt: at, endedAt: trip.endedAt, distanceMeters: pathLength(route.slice(index)) },
  ];
}
