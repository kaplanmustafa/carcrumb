import type { TripRecord, TripStatusName } from '../../../modules/carcrumb-detection';
import { formatLocale, localized, t, uses24HourClock } from '../../i18n';

/** "23 dk", "1 sa 5 dk", "2 sa". Under a minute shows "1 dk" (a trip is never 0 minutes). */
export function formatDuration(ms: number): string {
  const totalMin = Math.max(1, Math.round(ms / 60_000));
  const hours = Math.floor(totalMin / 60);
  const minutes = totalMin % 60;
  if (hours === 0) return t('unit.minutes', { minutes: formatNumber(minutes) });
  return minutes === 0
    ? t('unit.hours', { hours: formatNumber(hours) })
    : t('unit.hoursMinutes', { hours: formatNumber(hours), minutes: formatNumber(minutes) });
}

/** "850 m", "12,4 km" (decimal separator of the app language), "125 km" for long trips. */
export function formatDistance(meters: number): string {
  if (meters < 1000) return t('unit.meters', { value: formatNumber(Math.round(meters / 10) * 10) });
  const km = meters / 1000;
  return t('unit.km', { value: km >= 100 ? formatNumber(Math.round(km)) : formatNumber(km, 1) });
}

/**
 * Intl formatters are costly to build: one per (locale, 12/24-hour setting, kind). Only the Intl
 * APIs Hermes on iOS has are used here: DateTimeFormat and NumberFormat (no formatToParts).
 */
const cache = new Map<string, Intl.DateTimeFormat | Intl.NumberFormat>();
function cached<T extends Intl.DateTimeFormat | Intl.NumberFormat>(kind: string, make: (locale: string) => T): T {
  const key = `${formatLocale()}|${uses24HourClock()}|${kind}`;
  let f = cache.get(key) as T | undefined;
  if (!f) {
    f = make(formatLocale());
    cache.set(key, f);
  }
  return f;
}

export function formatNumber(n: number, fractionDigits = 0): string {
  return cached(`n${fractionDigits}`, (l) =>
    new Intl.NumberFormat(l, { minimumFractionDigits: fractionDigits, maximumFractionDigits: fractionDigits, useGrouping: false }),
  ).format(n);
}

/**
 * The device's 12/24-hour choice, when known (otherwise the language's default).
 * `hourCycle`, not `hour12`: Hermes turns `hour12: false` into 1–24 ("24:05") for languages that
 * default to 12 hours, and `hour12: true` into 0–11 ("00:05 PM") for those that default to 24.
 */
const hourOption = (): { hourCycle?: 'h12' | 'h23' } => {
  const h24 = uses24HourClock();
  return h24 === null ? {} : { hourCycle: h24 ? 'h23' : 'h12' };
};

/** "26 Kas 14:32". */
export function formatDateTime(ms: number): string {
  return cached('dateTime', (l) => new Intl.DateTimeFormat(l, { day: 'numeric', month: 'short', hour: '2-digit', minute: '2-digit', ...hourOption() })).format(
    new Date(ms),
  );
}

/** "14:32". */
export function formatTime(ms: number): string {
  return cached('time', (l) => new Intl.DateTimeFormat(l, { hour: '2-digit', minute: '2-digit', ...hourOption() })).format(new Date(ms));
}

/** Local midnight of the day `d` falls on. */
export const dayOf = (d: Date) => new Date(d.getFullYear(), d.getMonth(), d.getDate()).getTime();

/** "Bugün 14:32", "Dün 18:10", otherwise "26 Kas 14:32". */
export function formatWhen(ms: number, now: number = Date.now()): string {
  const today = new Date(now);
  const day = dayOf(new Date(ms));
  if (day === dayOf(today)) return t('date.today', { time: formatTime(ms) });
  if (day === new Date(today.getFullYear(), today.getMonth(), today.getDate() - 1).getTime()) {
    return t('date.yesterday', { time: formatTime(ms) });
  }
  return formatDateTime(ms);
}

/** Older than this, "x saat önce" says less than the day does. */
const AGO_LIMIT_MS = 12 * 3_600_000;

/** "Az önce", "12 dk önce", "2 saat önce · 14:32"; after 12 hours "Dün 18:10" (see formatWhen). */
export function formatAgo(ms: number, now: number = Date.now()): string {
  // `now` ticks (useNow): a park saved since the last tick is a moment "ahead" of it.
  const age = now - ms < 0 && now - ms > -60_000 ? 0 : now - ms;
  if (age < 0 || age >= AGO_LIMIT_MS) return formatWhen(ms, now);
  const minutes = Math.floor(age / 60_000);
  const hours = Math.floor(minutes / 60);
  const ago =
    minutes === 0
      ? t('ago.now')
      : hours === 0
        ? t('ago.minutes', { minutes: formatNumber(minutes) })
        : t('ago.hours', { count: hours });
  return `${ago} · ${formatTime(ms)}`;
}

/** "14:10 → 14:32". */
export function formatTimeRange(start: number, end: number): string {
  return t('trip.range', { start: formatTime(start), end: formatTime(end) });
}

/** "Bugün", "Dün", "26 Aralık"; with the year when it is not this one. */
export function formatDay(ms: number, now: number = Date.now()): string {
  const date = new Date(ms);
  const today = new Date(now);
  if (dayOf(date) === dayOf(today)) return t('day.today');
  if (dayOf(date) === new Date(today.getFullYear(), today.getMonth(), today.getDate() - 1).getTime()) return t('day.yesterday');
  if (date.getFullYear() === today.getFullYear()) return formatDayMonth(date);
  return cached('dayMonthYear', (l) => new Intl.DateTimeFormat(l, { day: 'numeric', month: 'long', year: 'numeric' })).format(date);
}

/** "28 Aralık" (day and full month name). */
export function formatDayMonth(date: Date): string {
  return cached('dayMonth', (l) => new Intl.DateTimeFormat(l, { day: 'numeric', month: 'long' })).format(date);
}

export const statusCopy: Record<TripStatusName, { label: string; note?: string }> = localized(
  ['confirmed', 'uncertain', 'recovered', 'open'] as const,
  (s) => {
    switch (s) {
      case 'uncertain':
        return { label: t('trip.status.uncertain'), note: t('trip.status.uncertainNote') };
      case 'recovered':
        return { label: t('trip.status.recovered'), note: t('trip.status.recoveredNote') };
      default:
        return { label: t(`trip.status.${s}`) };
    }
  },
);

/** Label of a trip the user added by hand (source 'manual'); shown instead of its status. */
export const MANUAL_TRIP = {
  get label() {
    return t('trip.manual');
  },
  get note() {
    return t('trip.manualNote');
  },
};

/** "23 dk · 12,4 km", or just the duration while distance is unknown. Open trips: "Devam ediyor". */
export function tripSummary(trip: TripRecord): string {
  if (trip.endedAt === null) return statusCopy.open.label;
  const parts = [formatDuration(trip.endedAt - trip.startedAt)];
  if (trip.distanceMeters !== null) parts.push(formatDistance(trip.distanceMeters));
  return parts.join(' · ');
}

/** Newest first by real start time (the bridge returns write order; see listTrips docs). */
export function sortTripsForHistory(trips: readonly TripRecord[]): TripRecord[] {
  return [...trips].sort((a, b) => b.startedAt - a.startedAt || b.id - a.id);
}
