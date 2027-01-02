/**
 * Decision log entries → rows ("Son kararlar", DECISIONS "Karar günlüğü"). Pure, so the mapping
 * is tested. Entries contain no coordinates, names or ids by design (see the bridge type).
 */
import type { DecisionLogCode, DecisionLogEntry } from '../../../modules/carcrumb-detection';
import { t } from '../../i18n';
import { formatDistance, formatNumber, formatWhen } from '../trips/format';

const seconds = (n: number) => t('unit.seconds', { value: formatNumber(Math.round(n)) });
const minutes = (n: number) => t('unit.minutes', { minutes: formatNumber(Math.round(n)) });
const speed = (n: number) => t('unit.kmh', { value: formatNumber(Math.round(n)) });
const plain = (n: number) => formatNumber(Math.round(n));
/** Whole metres: `formatDistance` rounds to 10 m, too coarse for a GPS error. */
const meters = (n: number) => t('unit.meters', { value: plain(n) });

/** Codes with numbers: the unit, and whether the limit is a minimum or a maximum. */
const measures: Partial<Record<DecisionLogCode, { format: (n: number) => string; limit: 'min' | 'max' }>> = {
  driveNotConfirmed: { format: speed, limit: 'min' },
  parkSkippedTooFewSteps: { format: plain, limit: 'min' },
  parkSkippedShortWalk: { format: seconds, limit: 'min' },
  shortTripDriveTooShort: { format: seconds, limit: 'min' },
  shortTripDriveTooOld: { format: minutes, limit: 'max' },
  shortTripTooFewSteps: { format: plain, limit: 'min' },
  shortTripTooClose: { format: formatDistance, limit: 'min' },
};

/** Codes with one number and no limit. */
const single: Partial<Record<DecisionLogCode, (n: number) => string>> = {
  tripsRecovered: (n) => t('log.count', { value: plain(n) }),
  parkSavedHigh: (n) => t('log.accuracy', { value: meters(n) }),
  parkSavedLow: (n) => t('log.accuracy', { value: meters(n) }),
  parkSavedUnlinked: (n) => t('log.accuracy', { value: meters(n) }),
  parkElevation: (n) => t('log.elevation', { value: t('unit.meters', { value: formatNumber(n, 1) }) }),
  parkSetManually: (n) => t('log.moved', { value: meters(n) }),
};

export type DecisionRow = { key: string; title: string; detail: string };

function measured({ code, value, limit }: DecisionLogEntry): string | null {
  if (value === null) return null;
  const one = single[code];
  if (one) return one(value);
  const m = measures[code];
  if (!m || limit === null) return null;
  return t(`log.${m.limit}`, { value: m.format(value), limit: m.format(limit) });
}

/** Order is kept (the bridge returns newest first). */
export function decisionRows(entries: readonly DecisionLogEntry[], now: number = Date.now()): DecisionRow[] {
  return entries.map((e, i) => ({
    // Counted from the oldest: a new entry on top does not change the other rows' keys.
    key: `${entries.length - i}-${e.at}-${e.code}`,
    title: t(`log.code.${e.code}`),
    detail: [formatWhen(e.at, now), measured(e)].filter((s) => s !== null).join(' · '),
  }));
}
