/** Trip history by day (DECISIONS "Sade ana ekran"): groups and the day's total. Pure. */
import type { TripRecord } from '../../../modules/carcrumb-detection';
import { dayOf, formatDistance, formatDuration } from './format';

/** Most trips the history reads; with this many the oldest day may be cut off. */
export const HISTORY_LIMIT = 200;

export type TripDay = { day: number; trips: TripRecord[]; total?: string };

/** Only trips known to be the user's own car count (uncertain and recovered ones may be a bus). */
export const countsInTotal = (trip: TripRecord): boolean => trip.status === 'confirmed' && trip.endedAt !== null;

/** `trips` newest first. A trip belongs to the day it started on. */
export function groupByDay(trips: readonly TripRecord[]): TripDay[] {
  const days: TripDay[] = [];
  for (const trip of trips) {
    const day = dayOf(new Date(trip.startedAt));
    const last = days[days.length - 1];
    if (last?.day === day) last.trips.push(trip);
    else days.push({ day, trips: [trip] });
  }
  const cutOff = trips.length >= HISTORY_LIMIT;
  return days.map((d, i) => ({ ...d, total: cutOff && i === days.length - 1 ? undefined : dayTotal(d.trips) }));
}

/** "1 sa 5 dk · 48,3 km", in the order of the rows below it; no distance if one of the trips has none (the sum would be too low). */
function dayTotal(trips: readonly TripRecord[]): string | undefined {
  const counted = trips.filter(countsInTotal);
  if (counted.length === 0) return undefined;
  // An end before the start (the clock was set back during the trip) must not shorten the day.
  const duration = formatDuration(counted.reduce((sum, trip) => sum + Math.max(0, (trip.endedAt ?? 0) - trip.startedAt), 0));
  if (counted.some((trip) => trip.distanceMeters === null)) return duration;
  return `${duration} · ${formatDistance(counted.reduce((sum, trip) => sum + (trip.distanceMeters ?? 0), 0))}`;
}
