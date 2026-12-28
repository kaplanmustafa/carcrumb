/**
 * Settings (Ayarlar): accepted car devices (DECISIONS "Araç Bluetooth'u"), route retention (DECISIONS "Rota saklama süresi") and deleting all
 * history (DECISIONS "Geçmişi silme kontrol listesi"; native `deleteAllHistory`).
 * Presentational: values and actions come in as props.
 */
import type { CarDeviceRecord, NotificationAuthorization, RouteRetention } from '../../../modules/carcrumb-detection';
import { ChoiceRow, Destination, DestructiveButton, InfoRow, LinkRow, NavLabel, NavRow, Section, ToggleRow, Txt } from '../../design/components';
import { t } from '../../i18n';
import { DIRECTIONS_APPS, type DirectionsApp } from '../parking/directions';

export const SETTINGS = 'settings';

export type { RouteRetention };

const RETENTIONS = ['threeMonths', 'twelveMonths', 'forever'] as const satisfies readonly RouteRetention[];

/** Route retention choices ("3 ay" / "12 ay" / "Süresiz"), in the app language. */
export const retentionOptions = (): readonly { value: RouteRetention; label: string }[] =>
  RETENTIONS.map((value) => ({ value, label: t(`settings.retention.${value}`) }));

export type DeleteStatus = 'idle' | 'deleting' | 'done' | 'failed';

const deleteStatusCopy = (status: Exclude<DeleteStatus, 'idle'>): string => t(`settings.delete.${status}`);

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
  onOpenPrivacyPolicy,
  directionsApp,
  onDirectionsAppChange,
  diagnosticsValue,
}: {
  /** Diagnostics page, pushed from the bottom of Settings. */
  diagnosticsValue?: string;
  /** Opens the privacy policy (Safari); only on the user's tap. */
  onOpenPrivacyPolicy: () => void;
  /** Map app of "Aracıma git" (DECISIONS "Yürüyüş rotası"). */
  directionsApp: DirectionsApp;
  onDirectionsAppChange: (app: DirectionsApp) => void;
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
    <Destination value={SETTINGS} title={t('settings.title')}>
      <Section
        title={t('settings.devices.title')}
        footer={t('settings.devices.footer')}>
        {carDevices === null ? (
          <Txt tone="secondary">{t('common.loading')}</Txt>
        ) : carDevices === 'failed' ? (
          <Txt tone="secondary">{t('settings.devices.failed')}</Txt>
        ) : carDevices.length === 0 ? (
          <Txt tone="secondary">{t('settings.devices.empty')}</Txt>
        ) : (
          carDevices.map((d) => (
            <CarDeviceRow key={d.uid} device={d} onRemove={() => onRemoveCarDevice(d.uid)} />
          ))
        )}
      </Section>

      <Section
        title={t('settings.notifications.title')}
        footer={
          notificationAuth === 'denied'
            ? t('settings.notifications.footerDenied')
            : notificationAuth === 'notDetermined'
              ? t('settings.notifications.footerNotDetermined')
              : t('settings.notifications.footer')
        }>
        {/* Never asked: shown off, so switching it on is the tap that asks for permission. */}
        <ToggleRow
          label={t('settings.notifications.toggle')}
          value={parkNotifications && notificationAuth !== 'notDetermined'}
          onChange={onParkNotificationsChange}
        />
      </Section>

      <Section
        title={t('settings.privacy.title')}
        footer={`${t('settings.privacy.footer')} ${t('home.directionsNote', { app: t(`settings.directions.${directionsApp}`) })}`}>
        {retention ? (
          <ChoiceRow label={t('settings.retention.label')} options={retentionOptions()} value={retention} onChange={onRetentionChange} />
        ) : (
          <Txt tone="secondary">{t('common.loading')}</Txt>
        )}
        <LinkRow label={t('settings.privacy.policy')} onPress={onOpenPrivacyPolicy} />
      </Section>

      <Section
        title={t('settings.directions.title')}
        footer={directionsApp === 'google' ? t('settings.directions.googleNote') : undefined}>
        <ChoiceRow
          label={t('settings.directions.label')}
          options={DIRECTIONS_APPS.map((value) => ({ value, label: t(`settings.directions.${value}`) }))}
          value={directionsApp}
          onChange={onDirectionsAppChange}
        />
      </Section>

      <Section
        title={t('settings.data.title')}
        footer={
          deleteStatus === 'idle'
            ? t('settings.data.footer')
            : deleteStatusCopy(deleteStatus)
        }>
        {/* Hidden while deleting: a second tap would start a redundant deletion. */}
        {deleteStatus === 'deleting' ? null : (
        <DestructiveButton
          label={t('settings.data.delete')}
          confirmTitle={t('settings.data.confirmTitle')}
          confirmMessage={t('settings.data.confirmMessage')}
          confirmLabel={t('settings.data.delete')}
          onConfirm={onDeleteHistory}
        />
        )}
      </Section>

      {diagnosticsValue ? (
        <Section>
          <NavRow value={diagnosticsValue}>
            <NavLabel title={t('diag.title')} iconName="diagnostics" />
          </NavRow>
        </Section>
      ) : null}
    </Destination>
  );
}

function CarDeviceRow({ device, onRemove }: { device: CarDeviceRecord; onRemove: () => void }) {
  return (
    <>
      <InfoRow label={device.name} value={device.isCar ? t('settings.device.car') : t('settings.device.notCar')} />
      <DestructiveButton
        label={t('settings.device.remove')}
        confirmTitle={t('settings.device.removeTitle', { name: device.name })}
        confirmMessage={
          device.isCar
            ? t('settings.device.removeCarMessage')
            : t('settings.device.removeNotCarMessage')
        }
        confirmLabel={t('settings.device.remove')}
        onConfirm={onRemove}
      />
    </>
  );
}
