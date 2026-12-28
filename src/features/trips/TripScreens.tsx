/**
 * Trip history (list) and trip detail (route map + facts). Rendered as <Destination>
 * pages of the home screen's navigation stack. Presentational: data comes in as props.
 */
import type { TripRecord } from '../../../modules/carcrumb-detection';
import { Destination, EmptyState, InfoRow, NavLabel, NavRow, Section, Txt } from '../../design/components';
import { RouteMap, RouteMapPage } from '../../design/RouteMap';
import { t } from '../../i18n';
import { cameraForRoute } from './camera';
import { formatDateTime, formatDistance, formatDuration, formatTime, MANUAL_TRIP, statusCopy } from './format';
import { TripEditSection, TripQuestionSection, type TripEditActions } from './EditScreens';
import { TripRow, tripValue } from './TripRow';
import type { RouteState } from './useTrips';

export const HISTORY = 'history';
export { tripValue };
/** Full-screen route map of a trip; opened from the trip page, so the route is normally there. */
export function TripMapPage({ trip, route }: { trip: TripRecord; route: RouteState }) {
  const value = tripMapValue(trip.id);
  const title = formatDateTime(trip.startedAt);
  const camera = route.status === 'ready' ? cameraForRoute(route.points) : null;
  if (route.status === 'ready' && camera) return <RouteMapPage value={value} title={title} points={route.points} camera={camera} />;
  return (
    <Destination value={value} title={title} smallTitle>
      <Section>
        <Txt tone="secondary">{route.status === 'loading' ? t('trip.routeLoading') : t('trip.routeError')}</Txt>
      </Section>
    </Destination>
  );
}

export const tripMapValue = (id: number) => `trip-map:${id}`;
export const tripMapIdFromValue = (value: string): number | null => {
  const m = /^trip-map:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};
export const tripIdFromValue = (value: string): number | null => {
  const m = /^trip:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};

export function HistoryPage({ trips, loaded, addTripValue }: { trips: TripRecord[]; loaded: boolean; addTripValue?: string }) {
  const empty = loaded && trips.length === 0;
  return (
    <Destination value={HISTORY} title={t('trips.title')}>
      {addTripValue ? (
        <Section>
          <NavRow value={addTripValue}>
            <NavLabel title={t('trips.add')} iconName="addTrip" />
          </NavRow>
        </Section>
      ) : null}
      {empty ? (
        <EmptyState
          title={t('trips.empty.title')}
          iconName="history"
          description={t('trips.empty.description')}
        />
      ) : (
        <Section footer={trips.some((trip) => trip.status === 'uncertain') ? t('trips.footer') : undefined}>
          {trips.map((trip) => (
            <TripRow key={trip.id} trip={trip} />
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
      {edit ? <TripQuestionSection trip={trip} hasUnlinkedPark={edit.hasUnlinkedPark ?? false} actions={edit.actions} /> : null}
      <Section>
        {route.status === 'loading' ? <Txt tone="secondary">{t('trip.routeLoading')}</Txt> : null}
        {route.status === 'error' ? <Txt tone="secondary">{t('trip.routeError')}</Txt> : null}
        {route.status === 'ready' && camera && route.points.length > 1 ? (
          <>
            <RouteMap points={route.points} camera={camera} />
            <NavRow value={tripMapValue(trip.id)}>
              <NavLabel title={t('map.fullScreen')} iconName="fullScreen" />
            </NavRow>
          </>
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
        {trip.status === 'confirmed' && !manual ? null : <InfoRow label={t('common.status')} value={status.label} />}
      </Section>
      {edit ? (
        <TripEditSection
          trip={trip}
          next={edit.next}
          canSplit={route.status === 'ready' && route.points.length >= 3}
          actions={edit.actions}
        />
      ) : null}
    </Destination>
  );
}
