import type { ParkingConfidence } from '../../../modules/carcrumb-detection';
import { localized, t } from '../../i18n';

/** How a park's confidence is explained to the user. */
export const confidenceCopy: Record<ParkingConfidence, { label: string; hint?: string }> = localized(
  ['high', 'low'] as const,
  (c) => (c === 'high' ? { label: t('park.confidence.high') } : { label: t('park.confidence.low'), hint: t('park.confidence.lowHint') }),
);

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
  get label() {
    return t('park.unlinked.label');
  },
  get hint() {
    return t('park.unlinked.hint');
  },
};
