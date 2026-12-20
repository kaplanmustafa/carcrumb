import type { ParkingConfidence } from '../../../modules/carcrumb-detection';

/** How a park's confidence is explained to the user. */
export const confidenceCopy: Record<ParkingConfidence, { label: string; hint?: string }> = {
  high: { label: 'Yüksek' },
  low: {
    label: 'Düşük',
    hint: 'Konum tahmini. Kapalı otopark gibi yerlerde birkaç on metre sapabilir; önceki parklar aşağıda.',
  },
};

/**
 * Park of an uncertain trip (no car link; DECISIONS "Bağlantısız park"): could be a bus or a
 * taxi, so it is shown as a possibility and the previous parks stay listed.
 */
export const unlinkedParkCopy = {
  title: 'Olası park',
  label: 'Araç bağlantısı yok',
  hint: 'Bu yolculukta telefon araca bağlı değildi; otobüs ya da taksi olabilir. Senin aracınsa yolculuğu Geçmiş’te “Bu benim aracımdı” ile onayla.',
};
