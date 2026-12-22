/**
 * Settings (Ayarlar): accepted car devices (DECISIONS "Araç Bluetooth'u"), route retention (DECISIONS "Rota saklama süresi") and deleting all
 * history (DECISIONS "Geçmişi silme kontrol listesi"; native `deleteAllHistory`).
 * Presentational: values and actions come in as props.
 */
import type { CarDeviceRecord, NotificationAuthorization, RouteRetention } from '../../../modules/carcrumb-detection';
import { ChoiceRow, Destination, DestructiveButton, InfoRow, Section, ToggleRow, Txt } from '../../design/components';

export const SETTINGS = 'settings';

export type { RouteRetention };

export const retentionOptions: readonly { value: RouteRetention; label: string }[] = [
  { value: 'threeMonths', label: '3 ay' },
  { value: 'twelveMonths', label: '12 ay' },
  { value: 'forever', label: 'Süresiz' },
];

export type DeleteStatus = 'idle' | 'deleting' | 'done' | 'failed';

const deleteStatusCopy: Record<Exclude<DeleteStatus, 'idle'>, string> = {
  deleting: 'Siliniyor…',
  done: 'Geçmiş silindi.',
  failed: 'Silme tamamlanamadı. Telefonun kilidi açıkken tekrar dene.',
};

export function SettingsPage({
  retention,
  onRetentionChange,
  deleteStatus,
  onDeleteHistory,
  carDevices,
  onRemoveCarDevice,
  parkNotifications,
  notificationAuth,
  onParkNotificationsChange,
}: {
  /** "Park bildirimi" setting (DECISIONS "Park bildirimi"). */
  parkNotifications: boolean;
  /** Notification permission; null while it is being read or unreadable. */
  notificationAuth: NotificationAuthorization | null;
  onParkNotificationsChange: (on: boolean) => void;
  /** Accepted car Bluetooth devices; null while they are being read, 'failed' if unreadable. */
  carDevices: CarDeviceRecord[] | null | 'failed';
  onRemoveCarDevice: (uid: string) => void;
  /** null while it is being read. */
  retention: RouteRetention | null;
  onRetentionChange: (value: RouteRetention) => void;
  deleteStatus: DeleteStatus;
  onDeleteHistory: () => void;
}) {
  return (
    <Destination value={SETTINGS} title="Ayarlar">
      <Section
        title="Araç cihazları"
        footer="“Aracım” cihazlarına bağlıyken yapılan yolculuklar aracın sayılır. “Araç değil” dediklerin bir daha sorulmaz. Kaldırdığın cihaz yeterli yolculuktan sonra yeniden sorulabilir.">
        {carDevices === null ? (
          <Txt tone="secondary">Yükleniyor…</Txt>
        ) : carDevices === 'failed' ? (
          <Txt tone="secondary">Araç cihazları okunamadı. Telefonun kilidi açıkken tekrar dene.</Txt>
        ) : carDevices.length === 0 ? (
          <Txt tone="secondary">Henüz yok. Telefonun aynı Bluetooth cihazına birkaç sürüşte bağlanırsa sorarız.</Txt>
        ) : (
          carDevices.map((d) => (
            <CarDeviceRow key={d.uid} device={d} onRemove={() => onRemoveCarDevice(d.uid)} />
          ))
        )}
      </Section>

      <Section
        title="Bildirimler"
        footer={
          notificationAuth === 'denied'
            ? 'Bildirim izni kapalı. Park bildirimi için iPhone Ayarlar → CarCrumb → Bildirimler\'den izin ver.'
            : notificationAuth === 'notDetermined'
              ? 'Park bildirimi için bildirim izni gerekir. Anahtarı açtığında izin istenir.'
              : 'Otomatik park kaydedilince kısa bir bildirim gelir; adres ya da konum içermez.'
        }>
        {/* Never asked: shown off, so switching it on is the tap that asks for permission. */}
        <ToggleRow
          label="Park bildirimi"
          value={parkNotifications && notificationAuth !== 'notDetermined'}
          onChange={onParkNotificationsChange}
        />
      </Section>

      <Section
        title="Gizlilik"
        footer="Süresi dolan yolculukların rotası silinir; tarih, süre ve mesafe kalır. Tüm veriler yalnızca bu cihazda tutulur.">
        {retention ? (
          <ChoiceRow label="Rotaları sakla" options={retentionOptions} value={retention} onChange={onRetentionChange} />
        ) : (
          <Txt tone="secondary">Yükleniyor…</Txt>
        )}
      </Section>

      <Section
        title="Veriler"
        footer={
          deleteStatus === 'idle'
            ? 'Tüm yolculuklar, rotalar ve park yerleri kalıcı olarak silinir. Geri alınamaz.'
            : deleteStatusCopy[deleteStatus]
        }>
        {/* Hidden while deleting: a second tap would start a redundant deletion. */}
        {deleteStatus === 'deleting' ? null : (
        <DestructiveButton
          label="Geçmişi sil"
          confirmTitle="Tüm geçmiş silinsin mi?"
          confirmMessage="Yolculuklar, rotalar ve kayıtlı park yerlerin bu cihazdan kalıcı olarak silinir. Araç cihazların kalır. Bu işlem geri alınamaz."
          confirmLabel="Geçmişi sil"
          onConfirm={onDeleteHistory}
        />
        )}
      </Section>
    </Destination>
  );
}

function CarDeviceRow({ device, onRemove }: { device: CarDeviceRecord; onRemove: () => void }) {
  return (
    <>
      <InfoRow label={device.name} value={device.isCar ? 'Aracım' : 'Araç değil'} />
      <DestructiveButton
        label="Kaldır"
        confirmTitle={`“${device.name}” kaldırılsın mı?`}
        confirmMessage={
          device.isCar
            ? 'Bu cihaza bağlıyken yapılan yolculuklar artık kendiliğinden aracın sayılmaz.'
            : 'Cevabın unutulur; cihaz yeterli yolculuktan sonra yeniden sorulabilir.'
        }
        confirmLabel="Kaldır"
        onConfirm={onRemove}
      />
    </>
  );
}
