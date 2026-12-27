/**
 * Trip history (list) and trip detail (route map + facts). Rendered as <Destination>
 * pages of the home screen's navigation stack. Presentational: data comes in as props.
 */
import type { TripRecord } from '../../../modules/carcrumb-detection';
import { DetailRow, Destination, EmptyState, InfoRow, NavRow, Section, Txt } from '../../design/components';
import { RouteMap } from '../../design/RouteMap';
import { t } from '../../i18n';
import { cameraForRoute } from './camera';
import { formatDateTime, formatDistance, formatDuration, formatTime, MANUAL_TRIP, statusCopy, tripSummary } from './format';
import { TripEditSection, type TripEditActions } from './EditScreens';
import type { RouteState } from './useTrips';

export const HISTORY = 'history';
export const tripValue = (id: number) => `trip:${id}`;
export const tripIdFromValue = (value: string): number | null => {
  const m = /^trip:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};

export function HistoryPage({ trips, loaded }: { trips: TripRecord[]; loaded: boolean }) {
  return (
    <Destination value={HISTORY} title={t('trips.title')}>
      {loaded && trips.length === 0 ? (
        <EmptyState
          title={t('trips.empty.title')}
          iconName="history"
          description={t('trips.empty.description')}
        />
      ) : (
        <Section footer={t('trips.footer')}>
          {trips.map((trip) => (
            <NavRow key={trip.id} value={tripValue(trip.id)}>
              <DetailRow
                title={formatDateTime(trip.startedAt)}
                detail={tripSummary(trip)}
                note={trip.source === 'manual' ? MANUAL_TRIP.label : trip.status === 'confirmed' ? undefined : statusCopy[trip.status].label}
              />
            </NavRow>
          ))}
        </Section>
      )}
    </Destination>
  );
}

export function TripPage({
  trip,
  route,
  edit,
}: {
  trip: TripRecord;
  route: RouteState;
  /** Manual corrections; omitted in previews. */
  /** hasUnlinkedPark: an uncertain trip that wrote an "Olası park" (DECISIONS "Bağlantısız park"). */
  edit?: { next: TripRecord | null; actions: TripEditActions; hasUnlinkedPark?: boolean };
}) {
  const camera = route.status === 'ready' ? cameraForRoute(route.points) : null;
  const manual = trip.source === 'manual';
  const status = manual ? MANUAL_TRIP : statusCopy[trip.status];
  return (
    <Destination value={tripValue(trip.id)} title={formatDateTime(trip.startedAt)}>
      <Section footer={t('trip.routeFooter')}>
        {route.status === 'loading' ? <Txt tone="secondary">{t('trip.routeLoading')}</Txt> : null}
        {route.status === 'error' ? <Txt tone="secondary">{t('trip.routeError')}</Txt> : null}
        {route.status === 'ready' && camera && route.points.length > 1 ? (
          <RouteMap points={route.points} camera={camera} />
        ) : null}
        {route.status === 'ready' && route.points.length < 2 ? (
          <Txt tone="secondary">{manual ? t('trip.noRouteManual') : t('trip.noRoute')}</Txt>
        ) : null}
      </Section>
      <Section footer={status.note}>
        <InfoRow label={t('trip.start')} value={formatTime(trip.startedAt)} />
        <InfoRow label={t('trip.end')} value={trip.endedAt === null ? statusCopy.open.label : formatTime(trip.endedAt)} />
        {trip.endedAt !== null ? <InfoRow label={t('trip.duration')} value={formatDuration(trip.endedAt - trip.startedAt)} /> : null}
        {trip.distanceMeters !== null ? <InfoRow label={t('trip.distance')} value={formatDistance(trip.distanceMeters)} /> : null}
        <InfoRow label={t('common.status')} value={status.label} />
      </Section>
      {edit ? (
        <TripEditSection
          trip={trip}
          next={edit.next}
          hasUnlinkedPark={edit.hasUnlinkedPark ?? false}
          canSplit={route.status === 'ready' && route.points.length >= 3}
          actions={edit.actions}
        />
      ) : null}
    </Destination>
  );
}
