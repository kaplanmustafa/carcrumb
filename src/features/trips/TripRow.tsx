/** One trip in a list (home screen, history): tapping it pushes the trip's page. */
import type { TripRecord } from '../../../modules/carcrumb-detection';
import { DetailRow, NavRow } from '../../design/components';
import { formatWhen, MANUAL_TRIP, statusCopy, tripSummary } from './format';

export const tripValue = (id: number) => `trip:${id}`;

export function TripRow({ trip }: { trip: TripRecord }) {
  return (
    <NavRow value={tripValue(trip.id)}>
      <DetailRow
        title={formatWhen(trip.startedAt)}
        detail={tripSummary(trip)}
        note={trip.source === 'manual' ? MANUAL_TRIP.label : trip.status === 'confirmed' ? undefined : statusCopy[trip.status].label}
      />
    </NavRow>
  );
}
