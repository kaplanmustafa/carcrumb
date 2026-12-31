import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';

import CarCrumbDetection, {
  type CarDeviceSuggestion,
  type DetectionStateName,
  type Diagnostics,
  type NotificationAuthorization,
  type ParkingRecord,
  type TripRecord,
} from '../../../modules/carcrumb-detection';
import { wasAsked } from '../permissions/asked';

export type HomeData = {
  loaded: boolean;
  state: DetectionStateName;
  diagnostics: Diagnostics | null;
  parking: ParkingRecord | null;
  recentParkings: ParkingRecord[];
  trips: TripRecord[];
  /** "Bu senin araban mı?" candidate (DECISIONS "Araç Bluetooth'u"); null when none. */
  carSuggestion: CarDeviceSuggestion | null;
  /** The database is not readable yet (device restarted and not unlocked). */
  storeUnavailable: boolean;
  /** iOS shows these dialogs once; see src/features/permissions/asked.ts. */
  motionAsked: boolean;
  alwaysAsked: boolean;
  /** Notification permission (DECISIONS "Park bildirimi"); null until read or unreadable. */
  notifications: NotificationAuthorization | null;
  notificationsAsked: boolean;
};

const TRIPS_FOR_HOME = 20;

const initial = (): HomeData => ({
  loaded: false,
  state: CarCrumbDetection.getState(),
  diagnostics: null,
  parking: null,
  recentParkings: [],
  trips: [],
  carSuggestion: null,
  storeUnavailable: false,
  motionAsked: wasAsked('motion'),
  alwaysAsked: wasAsked('always'),
  notifications: null,
  notificationsAsked: wasAsked('notifications'),
});

function errorCode(e: unknown): string | undefined {
  return typeof e === 'object' && e !== null && 'code' in e ? String((e as { code: unknown }).code) : undefined;
}

/**
 * Everything the home screen shows, read from the native module (Swift is the only writer).
 * Refreshes on mount, on every detection state change and when the app becomes active
 * (permissions may have changed in Settings). Contains coordinates: never log it.
 */
export function useHomeData(): { data: HomeData; refresh: () => Promise<void> } {
  const [data, setData] = useState<HomeData>(initial);
  const mounted = useRef(true);
  // Several refreshes can overlap (dialog closes → .then(refresh) and AppState 'active' at
  // once, plus state changes). Only the most recently started one may write.
  const latest = useRef(0);

  const refresh = useCallback(async () => {
    const run = ++latest.current;
    const diagnostics = await CarCrumbDetection.getDiagnostics().catch(() => null);
    const notifications = await CarCrumbDetection.getNotificationAuthorization().catch(() => null);
    let storeUnavailable = false;
    const read = async <T,>(fn: () => Promise<T>, fallback: T): Promise<T> => {
      try {
        return await fn();
      } catch (e) {
        if (errorCode(e) === 'ERR_STORE_UNAVAILABLE') storeUnavailable = true;
        return fallback;
      }
    };
    // Trips before parks: a park written in between is then seen with a still open trip, never the
    // other way round (a closed trip without its park would close the note page).
    const [trips, parking, recentParkings, carSuggestion] = await Promise.all([
      read(() => CarCrumbDetection.listTrips(TRIPS_FOR_HOME), [] as TripRecord[]),
      read(() => CarCrumbDetection.getLastParking(), null),
      read(() => CarCrumbDetection.listRecentParkings(), [] as ParkingRecord[]),
      read(() => CarCrumbDetection.getCarDeviceSuggestion(), null),
    ]);
    if (!mounted.current || run !== latest.current) return;
    setData({
      loaded: true,
      state: CarCrumbDetection.getState(),
      diagnostics,
      parking,
      recentParkings,
      trips,
      carSuggestion,
      storeUnavailable,
      motionAsked: wasAsked('motion'),
      alwaysAsked: wasAsked('always'),
      notifications,
      notificationsAsked: wasAsked('notifications'),
    });
  }, []);

  useEffect(() => {
    mounted.current = true;
    const stateSub = CarCrumbDetection.addListener('onStateChange', () => void refresh());
    const appSub = AppState.addEventListener('change', (s) => {
      if (s === 'active') void refresh();
    });
    // Subscribed first, then read: a change in between is not missed.
    void refresh();
    return () => {
      mounted.current = false;
      stateSub.remove();
      appSub.remove();
    };
  }, [refresh]);

  return { data, refresh };
}
