/**
 * Hand-added trips (DECISIONS "Konumsuz mod araçları"). The native store validates again and
 * has the last word; these checks only give the user a precise message before saving.
 */
import type { TripRecord } from '../../../modules/carcrumb-detection';

const MIN = 60_000;
export const MAX_MANUAL_TRIP_MS = 24 * 60 * MIN;
export const MAX_MANUAL_TRIP_KM = 2000;
/** Native rejects earlier starts (dates are stored as text with a 4-digit year). */
export const EARLIEST_MANUAL_TRIP = Date.UTC(2000, 0, 1);
/** The store accepts an end up to 60 s in the future (clock skew); the UI never offers one. */
const FUTURE_SLACK_MS = 60_000;

/** "12,5" / "12.5" / "" → metres; null = left empty; 'invalid' = not a usable number. */
export function parseKm(text: string): number | null | 'invalid' {
  const t = text.trim().replace(',', '.');
  if (t === '') return null;
  if (!/^\d+(\.\d+)?$/.test(t)) return 'invalid';
  const km = Number(t);
  return Number.isFinite(km) && km <= MAX_MANUAL_TRIP_KM ? km * 1000 : 'invalid';
}

/** Default form: ended a minute-rounded "now", started 30 min before. */
export function defaultManualTrip(now: number): { startedAt: number; endedAt: number } {
  const end = Math.floor(now / MIN) * MIN;
  return { startedAt: end - 30 * MIN, endedAt: end };
}

/** First problem with the form as Turkish text, or null when it can be saved. */
export function manualTripProblem(
  form: { startedAt: number; endedAt: number; km: string },
  trips: readonly TripRecord[],
  now: number,
): string | null {
  const { startedAt, endedAt } = form;
  if (startedAt < EARLIEST_MANUAL_TRIP) return 'Başlangıç 2000 yılından önce olamaz.';
  if (!(endedAt > startedAt)) return 'Bitiş, başlangıçtan sonra olmalı.';
  if (endedAt > now + FUTURE_SLACK_MS) return 'Bitiş ileri bir zamanda olamaz.';
  if (endedAt - startedAt > MAX_MANUAL_TRIP_MS) return 'Bir yolculuk en çok 24 saat sürebilir.';
  if (parseKm(form.km) === 'invalid') return `Mesafeyi km olarak gir (en çok ${MAX_MANUAL_TRIP_KM}).`;
  if (trips.some((t) => t.endedAt === null)) return 'Süren bir yolculuk varken yolculuk eklenemez.';
  // Touching endpoints are fine (one trip ends as the next starts).
  if (trips.some((t) => startedAt < (t.endedAt ?? now) && t.startedAt < endedAt)) {
    return 'Bu saatlerde kayıtlı başka bir yolculuk var.';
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
