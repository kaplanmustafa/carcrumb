/**
 * Design preview screens for CI screenshots (.github/workflows/screenshots.yml).
 *
 * Active only when the bundle is built with EXPO_PUBLIC_PREVIEW=1 (the module is always bundled;
 * in normal builds the branch is dead and the launch argument is never read). The screen to show
 * is picked with a simulator launch argument (`-previewScreen <name>`), which iOS puts into
 * NSUserDefaults and React Native's Settings API exposes. Normal builds never read the launch
 * argument and always show the real app.
 */
import { Settings } from 'react-native';

import type { Diagnostics, LocationAuthorization, ParkingRecord, TripRecord } from '../../../modules/carcrumb-detection';
import { InfoRow, PrimaryButton, Screen, SecondaryButton, Section, StatusLabel, Txt } from '../../design/components';
import { statePresentation } from '../detection/presentation';
import { HomeScreen, PARK_MAP } from '../home/HomeScreen';
import type { HomeData } from '../home/useHomeData';
import { OnboardingScreen } from '../permissions/OnboardingScreen';
import { SETTINGS } from '../settings/SettingsPage';
import { ADD_TRIP, FIX_PARK } from '../trips/EditScreens';
import { HISTORY, HistoryPage, TripPage, tripValue } from '../trips/TripScreens';
import { formatDistance, formatDuration } from '../trips/format';
import { t } from '../../i18n';

export type PreviewScreen =
  | 'states'
  | 'components'
  | 'permission'
  | 'motion'
  | 'always'
  | 'notifications'
  | 'home-parked'
  | 'home-low'
  | 'home-off'
  | 'history'
  | 'trip'
  | 'store-home'
  | 'store-history'
  | 'store-trip';

const SCREENS: readonly PreviewScreen[] = [
  'states',
  'components',
  'permission',
  'motion',
  'always',
  'notifications',
  'home-parked',
  'home-low',
  'home-off',
  'history',
  'trip',
  'store-home',
  'store-history',
  'store-trip',
];

/** The preview screen requested for this launch, or null for the real app. */
export function requestedPreview(): PreviewScreen | null {
  if (process.env.EXPO_PUBLIC_PREVIEW !== '1') return null;
  const value = Settings.get('previewScreen');
  return SCREENS.includes(value) ? (value as PreviewScreen) : null;
}

const noop = () => {};

// Synthetic data only. Coordinates stay in the synthetic box (41.0 / -40.0, open Atlantic):
// screenshots end up in CI artifacts.
const minutesAgo = (m: number) => Date.now() - m * 60_000;

function park(id: number, confidence: ParkingRecord['confidence'], parkedAt: number): ParkingRecord {
  return {
    id,
    tripId: id,
    latitude: 41.0 + id / 10_000,
    longitude: -40.0,
    accuracy: confidence === 'high' ? 5 : 60,
    confidence,
    parkedAt,
    source: 'auto',
    unlinked: false,
    note: confidence === 'high' ? t('parkNote.placeholder') : null,
  };
}

function diagnostics(authorization: LocationAuthorization): Diagnostics {
  return {
    engine: {
      started: true,
      state: 'PARKED',
      gpsActive: false,
      gpsRequested: false,
      geofenceActive: true,
      restGeofenceActive: false,
      carLinkConnected: false,
      traceRecording: false,
    },
    carLink: { route: 'speaker', knownCarConnected: false },
    location: { authorization, servicesEnabled: true },
    serviceSession: null,
    liveUpdates: null,
    motion: { available: true, authorization: 'authorized' },
  };
}

type HomePreview = 'home-parked' | 'home-low' | 'home-off';

function homeData(kind: HomePreview): HomeData {
  if (kind === 'home-off') {
    return {
      loaded: true,
      state: 'IDLE',
      diagnostics: diagnostics('denied'),
      parking: null,
      recentParkings: [],
      trips: [],
      carSuggestion: null,
      storeUnavailable: false,
      motionAsked: true,
      alwaysAsked: false,
      notifications: 'authorized',
      notificationsAsked: true,
    };
  }
  const trip: TripRecord = { id: 3, startedAt: minutesAgo(40), endedAt: minutesAgo(12), status: 'confirmed', distanceMeters: null, pendingParkNote: null, source: 'auto' };
  const current = park(3, kind === 'home-low' ? 'low' : 'high', minutesAgo(12));
  const recent =
    kind === 'home-low' ? [current, park(2, 'high', minutesAgo(26 * 60)), park(1, 'high', minutesAgo(50 * 60))] : [current];
  return {
    loaded: true,
    state: 'PARKED',
    // home-low also shows the "Always declined → Settings" card.
    diagnostics: diagnostics(kind === 'home-low' ? 'whenInUse' : 'always'),
    parking: current,
    recentParkings: recent,
    trips: [trip],
    carSuggestion: null,
    storeUnavailable: false,
    motionAsked: true,
    alwaysAsked: true,
    notifications: 'authorized',
    notificationsAsked: true,
  };
}

const previewActions = { onDirections: noop, onOpenSettings: noop };

const previewTrips: TripRecord[] = [
  { id: 5, startedAt: minutesAgo(40), endedAt: minutesAgo(12), status: 'confirmed', distanceMeters: 12_400, pendingParkNote: null, source: 'auto' },
  { id: 4, startedAt: minutesAgo(26 * 60), endedAt: minutesAgo(26 * 60 - 18), status: 'uncertain', distanceMeters: 6_800, pendingParkNote: null, source: 'auto' },
  { id: 3, startedAt: minutesAgo(50 * 60), endedAt: minutesAgo(50 * 60 - 65), status: 'confirmed', distanceMeters: 48_300, pendingParkNote: null, source: 'auto' },
  { id: 2, startedAt: minutesAgo(74 * 60), endedAt: minutesAgo(74 * 60 - 9), status: 'confirmed', distanceMeters: 2_100, pendingParkNote: null, source: 'auto' },
];

/** A synthetic loop inside the synthetic box (41.0 / -40.0, open Atlantic). */
const previewRoute = Array.from({ length: 40 }, (_, i) => {
  const a = (i / 39) * Math.PI * 1.5;
  return { latitude: 41.0 + 0.02 * Math.sin(a), longitude: -40.0 + 0.03 * (1 - Math.cos(a)), timestamp: minutesAgo(40 - (28 * i) / 39) };
});

/**
 * App Store screenshots only (user decision, 21 Dec 2026): an invented drive along İzmir's Kordon
 * (Atatürk Caddesi), a public seafront road, so the maps show a city instead of open ocean. The
 * car on the home screen (`store-home`) is parked where that drive ends.
 * Not anyone's real data; the synthetic-box rule for fixtures/traces is unaffected.
 */
const storeRouteCorners = [
  [38.4189, 27.1287],
  [38.4232, 27.1308],
  [38.4286, 27.1362],
  [38.433, 27.1392],
  [38.4378, 27.142],
  [38.441, 27.144],
] as const;
const storeRoute = storeRouteCorners.flatMap(([lat, lon], i) => {
  if (i === storeRouteCorners.length - 1) return [];
  const [nextLat, nextLon] = storeRouteCorners[i + 1];
  return Array.from({ length: 8 }, (_, j) => ({
    latitude: lat + ((nextLat - lat) * j) / 8,
    longitude: lon + ((nextLon - lon) * j) / 8,
    timestamp: minutesAgo(22 - (10 * (i * 8 + j)) / 40),
  }));
});

const storeTrips: TripRecord[] = [{ ...previewTrips[0], startedAt: minutesAgo(22), distanceMeters: 3_100 }, ...previewTrips.slice(1)];

function storeHomeData(): HomeData {
  const data = homeData('home-parked');
  const [latitude, longitude] = storeRouteCorners[storeRouteCorners.length - 1];
  const parking = { ...park(3, 'high', minutesAgo(12)), latitude, longitude };
  return { ...data, parking, recentParkings: [parking] };
}

function HistoryPreview({ withTrip, store = false }: { withTrip: boolean; store?: boolean }) {
  const path = withTrip ? [HISTORY, tripValue(5)] : [HISTORY];
  const trips = store ? storeTrips : previewTrips;
  return (
    <HomeScreen
      data={homeData('home-parked')}
      actions={previewActions}
      navigation={{
        path,
        onPathChange: noop,
        historyValue: HISTORY,
        destinations: (
          <>
            <HistoryPage trips={trips} loaded addTripValue={ADD_TRIP} />
            {withTrip ? (
              <TripPage
                trip={trips[0]}
                route={{ status: 'ready', points: store ? storeRoute : previewRoute }}
                onOpenMap={noop}
              />
            ) : null}
          </>
        ),
      }}
    />
  );
}

export function DesignPreview({ screen }: { screen: PreviewScreen }) {
  if (screen === 'permission') return <OnboardingScreen step="location" onContinue={noop} />;
  if (screen === 'motion') return <OnboardingScreen step="motion" onContinue={noop} />;
  if (screen === 'always') return <OnboardingScreen step="always" onContinue={noop} />;
  if (screen === 'notifications') return <OnboardingScreen step="notifications" onContinue={noop} />;
  if (screen === 'history') return <HistoryPreview withTrip={false} />;
  if (screen === 'trip') return <HistoryPreview withTrip />;
  if (screen === 'store-history') return <HistoryPreview withTrip={false} store />;
  if (screen === 'store-trip') return <HistoryPreview withTrip store />;
  if (screen === 'store-home' || screen === 'home-parked' || screen === 'home-low' || screen === 'home-off') {
    return (
      <HomeScreen
        data={screen === 'store-home' ? storeHomeData() : homeData(screen)}
        actions={previewActions}
        navigation={{
          path: [],
          onPathChange: noop,
          destinations: null,
          historyValue: HISTORY,
          settingsValue: SETTINGS,
          parkMapValue: PARK_MAP,
          fixParkValue: FIX_PARK,
          addTripValue: ADD_TRIP,
          recentTrips: screen === 'home-off' ? [] : screen === 'store-home' ? storeTrips : previewTrips,
        }}
      />
    );
  }

  if (screen === 'components') {
    return (
      <Screen title={t('preview.components')}>
        <Section title={t('preview.textRoles')}>
          <Txt role="title">{t('preview.title')}</Txt>
          <Txt role="heading">{t('preview.subtitle')}</Txt>
          <Txt>{t('preview.body')}</Txt>
          <Txt role="secondary" tone="secondary">
            {t('preview.secondary')}
          </Txt>
          <Txt role="metric">{`${formatDistance(12_400)} · ${formatDuration(23 * 60_000)}`}</Txt>
          <Txt role="caption" tone="tertiary">
            {t('preview.caption')}
          </Txt>
        </Section>
        <Section title={t('preview.infoRows')} footer={t('preview.infoRowsFooter')}>
          <InfoRow label={t('preview.lastPark')} value="14:32" />
          <InfoRow label={t('common.status')} value={t('common.on')} />
        </Section>
        <Section title={t('preview.buttons')}>
          <PrimaryButton label={t('preview.directions')} iconName="directions" onPress={noop} />
          <SecondaryButton label={t('trips.title')} iconName="history" onPress={noop} />
        </Section>
      </Screen>
    );
  }

  return (
    <Screen title={t('preview.states')}>
      {Object.values(statePresentation).map((p) => (
        <Section key={p.title}>
          <StatusLabel title={p.title} iconName={p.iconName} tone={p.tone} />
          <Txt tone="secondary">{p.description}</Txt>
        </Section>
      ))}
    </Screen>
  );
}
