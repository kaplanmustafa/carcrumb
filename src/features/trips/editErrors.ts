import type { ManualEditErrorCode } from '../../../modules/carcrumb-detection';
import { localized, t } from '../../i18n';

const CODES = [
  'ERR_TRIP_NOT_FOUND',
  'ERR_TRIP_OPEN',
  'ERR_INVALID_SPLIT_POINT',
  'ERR_TRIPS_NOT_ADJACENT',
  'ERR_INVALID_COORDINATE',
  'ERR_INVALID_ARGUMENT',
  'ERR_STORE_UNAVAILABLE',
  'ERR_STORE',
  'ERR_INVALID_TIME',
  'ERR_TRIP_OVERLAP',
  'ERR_NOT_NEWEST_TRIP',
  'ERR_MANUAL_TRIP',
] as const satisfies readonly ManualEditErrorCode[];

/** User-facing text for manual-edit rejections (native messages are English and generic). */
export const editErrorCopy: Record<ManualEditErrorCode, string> = localized(CODES, (code) => t(`editError.${code}`));

/** `error.code` of a native rejection, or '' when there is none. */
export function errorCodeOf(e: unknown): string {
  return typeof e === 'object' && e !== null && 'code' in e ? String((e as { code: unknown }).code) : '';
}

/** Maps a rejection to user text; unknown codes get a generic message (never the raw error). */
export function editErrorMessage(e: unknown): string {
  const code = errorCodeOf(e);
  return (CODES as readonly string[]).includes(code) ? editErrorCopy[code as ManualEditErrorCode] : t('editError.generic');
}
