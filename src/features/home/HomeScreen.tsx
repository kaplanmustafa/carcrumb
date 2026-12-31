/**
 * Home: "Arabam nerede" on a map, the latest trips, context-dependent permission cards
 * (DECISIONS "Sade ana ekran").
 * Presentational only (data and actions come in as props) so CI preview screens can
 * render it with synthetic data.
 */
import type { ParkingRecord, TripRecord } from '../../../modules/carcrumb-detection';
import type { ReactNode } from 'react';

import {
  NavLabel,
  NavRow,
  PrimaryButton,
  Screen,
  SecondaryButton,
  Section,
  StatusLabel,
  TimeRow,
  Txt,
} from '../../design/components';
import { ParkMap } from '../../design/RouteMap';
import { t } from '../../i18n';
import { statePresentation } from '../detection/presentation';
import { noteLocked, parkNoteValue, tripBeingParked, tripNoteValue } from '../parking/note';
import { confidenceHint, confidenceRowLabel, unlinkedParkCopy } from '../parking/presentation';
import { isLocationOff, needsAlwaysInSettings } from '../permissions/flow';
import { cameraForRoute } from '../trips/camera';
import { formatAgo } from '../trips/format';
import { TripRow } from '../trips/TripRow';
import type { HomeData } from './useHomeData';

export type HomeActions = {
  onDirections: (park: ParkingRecord) => void;
  onOpenSettings: () => void;
  /** Answer to "Bu senin araban mı?"; omitted in previews (the card is then hidden). */
  onAnswerCar?: (uid: string, isCar: boolean) => void;
};

const RECENT_TRIPS = 3;

/** Drill-down pages (history, trip detail) pushed from the home screen. */
export type HomeNavigation = {
  path: string[];
  onPathChange: (path: string[]) => void;
  destinations: ReactNode;
  historyValue: string;
  /** Newest first; the home screen shows the first few. */
  recentTrips?: readonly TripRecord[];
  /** Full-screen map of the current park. */
  parkMapValue?: string;
  /** Settings page (navigation bar button). */
  settingsValue?: string;
  /** Manual park correction / marking page. */
  fixParkValue?: string;
  /** Add a trip by hand (konumsuz mod). */
  addTripValue?: string;
};

/** Full-screen map of the current park. */
export const PARK_MAP = 'park-map';

export function HomeScreen({
  data,
  actions,
  navigation,
  now = Date.now(),
}: {
  data: HomeData;
  actions: HomeActions;
  navigation?: HomeNavigation;
  /** For "2 saat önce"; ticks while the app is open (useNow). */
  now?: number;
}) {
  const location = data.diagnostics?.location;
  const locationOff = location ? isLocationOff(location.authorization, location.servicesEnabled) : false;
  const alwaysInSettings = location ? needsAlwaysInSettings(location.authorization, data.alwaysAsked, location.servicesEnabled) : false;
  const park = data.parking;
  const alternatives = park && park.confidence === 'low' ? data.recentParkings.filter((p) => p.id !== park.id) : [];
  const state = statePresentation[data.state];
  const suggestion = actions.onAnswerCar ? data.carSuggestion : null;
  const parkTitle = !park
    ? ''
    : park.unlinked
      ? unlinkedParkCopy.title
      : park.source === 'manual'
        ? t('home.park.manual')
        : park.confidence === 'high'
          ? t('home.park.parkedAt')
          : t('home.park.titleLow');
  const parkCamera = park ? cameraForRoute([park]) : null;
  // The status is worth a row only while something is happening; at rest the park says it all.
  const active = data.state !== 'IDLE' && data.state !== 'PARKED';
  const parkingTrip = tripBeingParked(data);
  const parkHint = !park ? undefined : park.unlinked ? unlinkedParkCopy.hint : confidenceHint(park.confidence);
  // DECISIONS "Konumsuz mod araçları": always available; up front while location is off.
  const parkRow = navigation?.fixParkValue ? (
    <NavRow value={navigation.fixParkValue}>
      <NavLabel title={park ? t('park.fix') : t('park.mark')} iconName="edit" />
    </NavRow>
  ) : null;
  const addTripRow = navigation?.addTripValue ? (
    <NavRow value={navigation.addTripValue}>
      <NavLabel title={t('trips.add')} iconName="addTrip" />
    </NavRow>
  ) : null;

  /** A quick second tap must not push the page twice. */
  const push = (value: string | undefined) => {
    if (navigation && value && !navigation.path.includes(value)) navigation.onPathChange([...navigation.path, value]);
  };
  const settingsValue = navigation?.settingsValue;
  const settings =
    navigation && settingsValue
      ? {
          label: t('settings.title'),
          iconName: 'settings' as const,
          onPress: () => push(settingsValue),
        }
      : undefined;

  return (
    <Screen
      title="CarCrumb"
      path={navigation?.path}
      onPathChange={navigation?.onPathChange}
      action={settings}
      destinations={navigation?.destinations}>
      {locationOff ? (
        <Section title={t('home.locationOff.title')} footer={t('home.locationOff.footer')}>
          <StatusLabel title={t('home.locationOff.status')} iconName="locationOff" tone="uncertain" />
          <Txt tone="secondary">{t('home.locationOff.body')}</Txt>
          <PrimaryButton label={t('home.openSettings')} iconName="settings" onPress={actions.onOpenSettings} />
        </Section>
      ) : null}

      {suggestion ? (
        <Section title={t('home.car.title')} footer={t('home.car.footer')}>
          <Txt>{t('home.car.body', { count: suggestion.trips, name: suggestion.name })}</Txt>
          <PrimaryButton label={t('home.car.yes')} iconName="car" onPress={() => actions.onAnswerCar?.(suggestion.uid, true)} />
          <SecondaryButton label={t('home.car.no')} onPress={() => actions.onAnswerCar?.(suggestion.uid, false)} />
        </Section>
      ) : null}

      {locationOff && (parkRow || addTripRow) ? (
        <Section title={t('home.manual.title')} footer={t('home.manual.footer')}>
          {parkRow}
          {addTripRow}
        </Section>
      ) : null}

      {active ? (
        <Section footer={state.description}>
          <StatusLabel title={state.title} iconName={state.iconName} tone={state.tone} />
          {navigation && parkingTrip ? (
            <NavRow value={tripNoteValue(parkingTrip.id)}>
              <NavLabel title={parkingTrip.pendingParkNote ?? t('parkNote.add')} iconName="parkNote" />
            </NavRow>
          ) : null}
        </Section>
      ) : null}

      <Section title={t('home.park.section')} footer={parkHint}>
        {park ? (
          <>
            {parkCamera ? (
              <ParkMap
                camera={parkCamera}
                onPress={navigation?.parkMapValue ? () => push(navigation.parkMapValue) : undefined}
              />
            ) : null}
            <StatusLabel
              title={`${parkTitle} · ${formatAgo(park.parkedAt, now)}`}
              iconName="parked"
              tone={park.confidence === 'high' ? 'parked' : 'pending'}
            />
            <PrimaryButton label={t('home.park.directions')} iconName="directions" onPress={() => actions.onDirections(park)} />
            {navigation && !noteLocked(data.state) ? (
              <NavRow value={parkNoteValue(park.id)}>
                <NavLabel title={park.note ?? t('parkNote.add')} iconName="parkNote" />
              </NavRow>
            ) : null}
            {/* "Park yerini düzelt" is on the full-screen map; here only if that cannot open. */}
            {locationOff || (parkCamera && navigation?.parkMapValue) ? null : parkRow}
          </>
        ) : (
          <>
            <Txt>{data.storeUnavailable ? t('home.park.storeUnavailable') : t('home.park.none')}</Txt>
            <Txt tone="secondary">
              {locationOff
                ? t('home.park.noneLocationOff')
                : t('home.park.noneHint')}
            </Txt>
            {locationOff ? null : parkRow}
          </>
        )}
      </Section>

      {alternatives.length > 0 ? (
        <Section title={t('home.previous.title')} footer={t('home.previous.footer')}>
          {alternatives.map((p) => (
            <ParkAlternative key={p.id} park={p} onDirections={actions.onDirections} />
          ))}
        </Section>
      ) : null}

      {alwaysInSettings ? (
        <Section title={t('home.always.title')} footer={t('home.always.footer')}>
          <Txt>{t('home.always.body')}</Txt>
          <PrimaryButton label={t('home.openSettings')} iconName="settings" onPress={actions.onOpenSettings} />
        </Section>
      ) : null}

      {navigation ? (
        <Section title={t('trips.title')}>
          {(navigation.recentTrips ?? []).slice(0, RECENT_TRIPS).map((trip) => (
            <TripRow key={trip.id} trip={trip} />
          ))}
          <NavRow value={navigation.historyValue}>
            <NavLabel title={t('trips.all')} iconName="history" />
          </NavRow>
        </Section>
      ) : null}
    </Screen>
  );
}

function ParkAlternative({ park, onDirections }: { park: ParkingRecord; onDirections: (p: ParkingRecord) => void }) {
  return (
    <>
      <TimeRow
        label={park.unlinked ? unlinkedParkCopy.title : confidenceRowLabel(park.confidence)}
        date={new Date(park.parkedAt)}
      />
      {park.note ? <Txt tone="secondary">{park.note}</Txt> : null}
      <SecondaryButton label={t('home.previous.directions')} iconName="directions" onPress={() => onDirections(park)} />
    </>
  );
}
