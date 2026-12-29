/** One trip in a list (home screen, history): tapping it pushes the trip's page. */
import type { TripRecord } from '../../../modules/carcrumb-detection';
import { DetailRow, NavRow } from '../../design/components';
import { formatTime, formatTimeRange, formatWhen, MANUAL_TRIP, statusCopy, tripSummary } from './format';

export const tripValue = (id: number) => `trip:${id}`;

/** "14:10 → 14:32"; a trip still going on has only its start. */
export const tripTimes = (trip: TripRecord): string =>
  trip.endedAt === null ? formatTime(trip.startedAt) : formatTimeRange(trip.startedAt, trip.endedAt);

export const tripNote = (trip: TripRecord): string | undefined =>
  trip.source === 'manual' ? MANUAL_TRIP.label : trip.status === 'confirmed' ? undefined : statusCopy[trip.status].label;

/** `underDay`: the row stands under its day's title, so it shows only the times. */
export function TripRow({ trip, underDay = false }: { trip: TripRecord; underDay?: boolean }) {
  return (
    <NavRow value={tripValue(trip.id)}>
      <DetailRow
        title={underDay ? tripTimes(trip) : formatWhen(trip.startedAt)}
        detail={tripSummary(trip)}
        note={tripNote(trip)}
      />
    </NavRow>
  );
}
