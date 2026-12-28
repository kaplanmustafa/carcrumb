import type { ParkingConfidence } from '../../../modules/carcrumb-detection';
import { t } from '../../i18n';

/** Explanation under an estimated park; a high-confidence one needs none. */
export const confidenceHint = (c: ParkingConfidence): string | undefined => (c === 'low' ? t('park.confidence.lowHint') : undefined);

/** "Yüksek güven" / "Düşük güven": a separate entry so languages can inflect the adjective. */
export const confidenceRowLabel = (c: ParkingConfidence): string => t(c === 'high' ? 'park.confidenceRow.high' : 'park.confidenceRow.low');

/**
 * Park of an uncertain trip (no car link; DECISIONS "Bağlantısız park"): could be a bus or a
 * taxi, so it is shown as a possibility and the previous parks stay listed.
 */
export const unlinkedParkCopy = {
  get title() {
    return t('park.unlinked.title');
  },
  get hint() {
    return t('park.unlinked.hint');
  },
};
