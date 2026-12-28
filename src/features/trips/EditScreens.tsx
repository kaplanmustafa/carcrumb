/**
 * Manual corrections (DECISIONS "Manuel düzeltmeler"): trip actions section, split page,
 * park correction page. Presentational; data and actions come in as props.
 */
import type { RoutePoint, TripRecord } from '../../../modules/carcrumb-detection';
import {
  DateTimeRow,
  Destination,
  DestructiveButton,
  Disclosure,
  InfoRow,
  NavLabel,
  NavRow,
  NumberField,
  PrimaryButton,
  RangeRow,
  Section,
  Txt,
} from '../../design/components';
import { PickPointMap, RouteMap } from '../../design/RouteMap';
import { t } from '../../i18n';
import { cameraForRoute, type RouteCoordinate } from './camera';
import { canEdit, splitPreview, splitRange } from './edit';
import { EARLIEST_MANUAL_TRIP } from './manualTrip';
import { formatDistance, formatTime } from './format';

export const splitValue = (id: number) => `split:${id}`;
export const splitIdFromValue = (value: string): number | null => {
  const m = /^split:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};
export const FIX_PARK = 'fixpark';
/** Pin page opened right after adding a trip: the pin is bound to that trip. */
export const fixParkValue = (tripId: number) => `fixpark:${tripId}`;
export const fixParkTripFromValue = (value: string): number | null => {
  const m = /^fixpark:(\d+)$/.exec(value);
  return m ? Number(m[1]) : null;
};
export const isFixParkValue = (value: string) => value === FIX_PARK || fixParkTripFromValue(value) !== null;
export const ADD_TRIP = 'addtrip';

export type TripEditActions = {
  onSetConfirmed: (trip: TripRecord, confirmed: boolean) => void;
  onDelete: (trip: TripRecord) => void;
  onMergeWithNext: (trip: TripRecord, next: TripRecord) => void;
};

/**
 * "Bu senin aracın mıydı?" on a trip nobody vouched for yet: uncertain (no car link) or
 * recovered (DECISIONS "Kurtarma": counts only once the user confirms it).
 */
export function TripQuestionSection({
  trip,
  actions,
  hasUnlinkedPark = false,
}: {
  trip: TripRecord;
  /** Uncertain trip with an "Olası park": "Benim aracım değildi" removes it. */
  hasUnlinkedPark?: boolean;
  actions: TripEditActions;
}) {
  if (!canEdit(trip) || trip.source === 'manual') return null;
  if (trip.status !== 'uncertain' && trip.status !== 'recovered') return null;
  return (
    <Section title={t('trip.question')}>
      <PrimaryButton label={t('edit.confirmMine')} iconName="confirm" onPress={() => actions.onSetConfirmed(trip, true)} />
      {trip.status === 'recovered' ? (
        <NotMyCarButton trip={trip} actions={actions} message={t('edit.markUncertain.messageRecovered')} />
      ) : hasUnlinkedPark ? (
        <DestructiveButton
          label={t('edit.notCar')}
          confirmTitle={t('edit.removeUnlinked.title')}
          confirmMessage={t('edit.removeUnlinked.message')}
          confirmLabel={t('edit.removeUnlinked.confirm')}
          onConfirm={() => actions.onSetConfirmed(trip, false)}
        />
      ) : null}
    </Section>
  );
}

function NotMyCarButton({ trip, actions, message }: { trip: TripRecord; actions: TripEditActions; message: string }) {
  return (
    <DestructiveButton
      label={t('edit.notCar')}
      confirmTitle={t('edit.markUncertain.title')}
      confirmMessage={message}
      confirmLabel={t('edit.markUncertain.confirm')}
      onConfirm={() => actions.onSetConfirmed(trip, false)}
    />
  );
}

/** "Düzenle" at the bottom of a trip page: corrections, folded. Nothing for a running trip. */
export function TripEditSection({
  trip,
  next,
  canSplit,
  actions,
}: {
  trip: TripRecord;
  /** The merge target (next trip), if any. */
  next: TripRecord | null;
  canSplit: boolean;
  actions: TripEditActions;
}) {
  if (!canEdit(trip)) return null;
  // DECISIONS "Konumsuz mod araçları": a hand-added trip can only be deleted.
  const manual = trip.source === 'manual';
  return (
    <Section>
      <Disclosure label={t('edit.title')}>
        {trip.status === 'confirmed' && !manual ? (
          <NotMyCarButton trip={trip} actions={actions} message={t('edit.markUncertain.message')} />
        ) : null}
        {canSplit && !manual ? (
          <NavRow value={splitValue(trip.id)}>
            <NavLabel title={t('edit.split')} iconName="split" />
          </NavRow>
        ) : null}
        {next && !manual ? (
          <DestructiveButton
            label={t('edit.merge')}
            confirmTitle={t('edit.merge.title')}
            confirmMessage={t('edit.merge.message', { time: formatTime(next.startedAt) })}
            confirmLabel={t('edit.merge.confirm')}
            onConfirm={() => actions.onMergeWithNext(trip, next)}
          />
        ) : null}
        <DestructiveButton
          label={t('edit.delete')}
          confirmTitle={t('edit.delete.title')}
          confirmMessage={t('edit.delete.message')}
          confirmLabel={t('common.delete')}
          onConfirm={() => actions.onDelete(trip)}
        />
      </Disclosure>
    </Section>
  );
}

/** "10:05–10:20 · 3,1 km": one part of a split preview. */
const partText = (part: { startedAt: number; endedAt: number; distanceMeters: number }) =>
  t('split.part', { start: formatTime(part.startedAt), end: formatTime(part.endedAt), distance: formatDistance(part.distanceMeters) });

/** Choose a route point and split the trip there. */
export function SplitPage({
  trip,
  route,
  status = 'ready',
  index,
  onIndexChange,
  onSplit,
}: {
  trip: TripRecord;
  route: RoutePoint[];
  /** Route load state; `route` is only meaningful when 'ready'. */
  status?: 'loading' | 'ready' | 'error';
  index: number;
  onIndexChange: (index: number) => void;
  onSplit: (trip: TripRecord, atIndex: number) => void;
}) {
  const range = status === 'ready' ? splitRange(route) : null;
  const preview = range ? splitPreview(trip, route, index) : null;
  const camera = cameraForRoute(route);
  return (
    <Destination value={splitValue(trip.id)} title={t('edit.split')}>
      {range && preview && camera ? (
        <>
          <Section footer={t('split.footer')}>
            <RouteMap points={route} camera={camera} highlight={route[index]} />
            <RangeRow value={index} min={range.min} max={range.max} onChange={onIndexChange} />
          </Section>
          <Section title={t('split.result')} footer={t('split.resultFooter')}>
            <InfoRow
              label={t('split.first')}
              value={partText(preview[0])}
            />
            <InfoRow
              label={t('split.second')}
              value={partText(preview[1])}
            />
            <PrimaryButton label={t('split.action')} iconName="split" onPress={() => onSplit(trip, index)} />
          </Section>
        </>
      ) : (
        <Section>
          <Txt tone="secondary">
            {status === 'loading'
              ? t('trip.routeLoading')
              : status === 'error'
                ? t('trip.routeError')
                : t('split.notEnough')}
          </Txt>
        </Section>
      )}
    </Destination>
  );
}

/** Tap the map where the car is; save makes it a manual, high-confidence park. */
export function FixParkPage({
  value = FIX_PARK,
  title,
  center,
  picked,
  onPick,
  onSave,
  showUserLocation,
}: {
  /** Navigation value of this page (FIX_PARK or fixParkValue(tripId)). */
  value?: string;
  /** Defaults to "Park yerini düzelt". */
  title?: string;
  /** Fixed camera centre chosen when the page opens (current park); taps do not move it. */
  center: RouteCoordinate | null;
  picked: RouteCoordinate | null;
  onPick: (point: RouteCoordinate) => void;
  onSave: (point: RouteCoordinate) => void;
  showUserLocation: boolean;
}) {
  return (
    <Destination value={value} title={title ?? t('park.fix')}>
      <Section footer={showUserLocation ? t('fixPark.hintWithLocation') : t('fixPark.hint')}>
        {center ? (
          <PickPointMap
            camera={{ coordinates: center, zoom: 17 }}
            picked={picked}
            onPick={onPick}
            showUserLocation={showUserLocation}
          />
        ) : (
          <PickPointMap
            camera={{ coordinates: { latitude: 0, longitude: 0 }, zoom: 3 }}
            picked={picked}
            onPick={onPick}
            showUserLocation={showUserLocation}
          />
        )}
      </Section>
      {picked ? (
        <Section footer={t('fixPark.saveFooter')}>
          <PrimaryButton label={t('fixPark.save')} iconName="edit" onPress={() => onSave(picked)} />
        </Section>
      ) : null}
    </Destination>
  );
}

/** Add a trip by hand (konumsuz mod): start/end, optional km. `problem` blocks saving. */
export function AddTripPage({
  startedAt,
  endedAt,
  now,
  problem,
  onStartChange,
  onEndChange,
  onKmChange,
  onSave,
}: {
  startedAt: number;
  endedAt: number;
  now: number;
  problem: string | null;
  onStartChange: (ms: number) => void;
  onEndChange: (ms: number) => void;
  onKmChange: (text: string) => void;
  onSave: () => void;
}) {
  return (
    <Destination value={ADD_TRIP} title={t('trips.add')}>
      <Section footer={t('addTrip.footer')}>
        <DateTimeRow label={t('trip.start')} value={startedAt} min={EARLIEST_MANUAL_TRIP} max={now} onChange={onStartChange} />
        <DateTimeRow label={t('trip.end')} value={endedAt} max={now} onChange={onEndChange} />
        <NumberField label={t('addTrip.distance')} placeholder={t('addTrip.optional')} onChange={onKmChange} />
      </Section>
      <Section footer={problem ?? t('addTrip.saveFooter')}>
        {problem ? null : <PrimaryButton label={t('addTrip.save')} iconName="confirm" onPress={onSave} />}
      </Section>
    </Destination>
  );
}
