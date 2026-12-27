/**
 * Hand-added trips (DECISIONS "Konumsuz mod araçları"). The native store validates again and
 * has the last word; these checks only give the user a precise message before saving.
 */
import type { TripRecord } from '../../../modules/carcrumb-detection';
import { t } from '../../i18n';

const MIN = 60_000;
export const MAX_MANUAL_TRIP_MS = 24 * 60 * MIN;
export const MAX_MANUAL_TRIP_KM = 2000;
/** Native rejects earlier starts (dates are stored as text with a 4-digit year). */
export const EARLIEST_MANUAL_TRIP = Date.UTC(2000, 0, 1);
/** The store accepts an end up to 60 s in the future (clock skew); the UI never offers one. */
const FUTURE_SLACK_MS = 60_000;

/** Arabic-Indic (٠–٩) and Persian (۰–۹) digits → ASCII; Arabic decimal separator (٫) → '.'. */
function asciiDigits(text: string): string {
  return text
    .replace(/[\u0660-\u0669]/g, (d) => String(d.charCodeAt(0) - 0x0660))
    .replace(/[\u06F0-\u06F9]/g, (d) => String(d.charCodeAt(0) - 0x06f0))
    .replace(/\u066B/g, '.');
}

/**
 * "12,5" / "12.5" / "١٢٫٥" / "" → metres; null = left empty; 'invalid' = not a usable number.
 * The decimal pad types the device's own digits and separator (Arabic regions: ١٢٫٥).
 */
export function parseKm(text: string): number | null | 'invalid' {
  const s = asciiDigits(text.trim()).replace(',', '.');
  if (s === '') return null;
  if (!/^\d+(\.\d+)?$/.test(s)) return 'invalid';
  const km = Number(s);
  return Number.isFinite(km) && km <= MAX_MANUAL_TRIP_KM ? km * 1000 : 'invalid';
}

/** Default form: ended a minute-rounded "now", started 30 min before. */
export function defaultManualTrip(now: number): { startedAt: number; endedAt: number } {
  const end = Math.floor(now / MIN) * MIN;
  return { startedAt: end - 30 * MIN, endedAt: end };
}

/** First problem with the form as user text, or null when it can be saved. */
export function manualTripProblem(
  form: { startedAt: number; endedAt: number; km: string },
  trips: readonly TripRecord[],
  now: number,
): string | null {
  const { startedAt, endedAt } = form;
  if (startedAt < EARLIEST_MANUAL_TRIP) return t('addTrip.problem.tooEarly');
  if (!(endedAt > startedAt)) return t('addTrip.problem.endBeforeStart');
  if (endedAt > now + FUTURE_SLACK_MS) return t('addTrip.problem.endInFuture');
  if (endedAt - startedAt > MAX_MANUAL_TRIP_MS) return t('addTrip.problem.tooLong');
  if (parseKm(form.km) === 'invalid') return t('addTrip.problem.invalidKm', { max: MAX_MANUAL_TRIP_KM });
  if (trips.some((t) => t.endedAt === null)) return t('addTrip.problem.openTrip');
  // Touching endpoints are fine (one trip ends as the next starts).
  if (trips.some((t) => startedAt < (t.endedAt ?? now) && t.startedAt < endedAt)) {
    return t('addTrip.problem.overlap');
  }
  return null;
}

/**
 * Whether the new trip will be the newest in the store's list order (then the park pin page
 * opens right after saving). Mirrors the native placement: it is newest exactly when the
 * trip starting last before it is the newest listed one. `listed` = listTrips order.
 */
export function willBeNewest(listed: readonly TripRecord[], startedAt: number): boolean {
  if (listed.length === 0) return true;
  let prev: TripRecord | undefined;
  for (const t of listed) {
    if (t.startedAt < startedAt && (prev === undefined || t.startedAt > prev.startedAt)) prev = t;
  }
  return prev !== undefined && prev.id === listed[0].id;
}
