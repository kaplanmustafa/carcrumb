import type { ManualEditErrorCode } from '../../../modules/carcrumb-detection';

/** User-facing Turkish text for manual-edit rejections (native messages are English and generic). */
export const editErrorCopy: Record<ManualEditErrorCode, string> = {
  ERR_TRIP_NOT_FOUND: 'Bu yolculuk artık yok.',
  ERR_TRIP_OPEN: 'Süren bir yolculuk düzeltilemez. Yolculuk bitince tekrar dene.',
  ERR_INVALID_SPLIT_POINT: 'Bu noktadan bölünemez. Rotanın başı ve sonu dışında bir nokta seç.',
  ERR_TRIPS_NOT_ADJACENT: 'Bu iki yolculuk ardışık değil; birleştirilemez.',
  ERR_INVALID_COORDINATE: 'Seçilen nokta geçersiz.',
  ERR_INVALID_ARGUMENT: 'Düzeltme uygulanamadı.',
  ERR_STORE_UNAVAILABLE: 'Kayıtlar şu an okunamıyor. Telefonun kilidi açıkken tekrar dene.',
  ERR_STORE: 'Düzeltme kaydedilemedi.',
  ERR_INVALID_TIME: 'Saatleri ya da mesafeyi kontrol et: bitiş başlangıçtan sonra, şimdiden önce olmalı; en çok 24 saat ve 2000 km.',
  ERR_TRIP_OVERLAP: 'Bu saatlerde kayıtlı başka bir yolculuk var.',
  ERR_NOT_NEWEST_TRIP: 'Bu yolculuktan sonra yeni bir yolculuk kaydedildi; park yeri artık ona bağlanamaz.',
  ERR_MANUAL_TRIP: 'Elle eklenen yolculuk bölünemez, birleştirilemez; yanlışsa silebilirsin.',
};

/** `error.code` of a native rejection, or '' when there is none. */
export function errorCodeOf(e: unknown): string {
  return typeof e === 'object' && e !== null && 'code' in e ? String((e as { code: unknown }).code) : '';
}

/** Maps a rejection to Turkish text; unknown codes get a generic message (never the raw error). */
export function editErrorMessage(e: unknown): string {
  return (editErrorCopy as Record<string, string>)[errorCodeOf(e)] ?? 'Düzeltme uygulanamadı.';
}
