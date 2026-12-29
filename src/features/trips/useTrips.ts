import { useCallback, useEffect, useRef, useState } from 'react';
import { AppState } from 'react-native';

import CarCrumbDetection, { type RoutePoint, type TripRecord } from '../../../modules/carcrumb-detection';
import { HISTORY_LIMIT } from './days';
import { sortTripsForHistory } from './format';

type TripsState = {
  /** Newest start first (for display). */
  trips: TripRecord[];
  /** As the store lists them (its list order, newest first): merge adjacency uses this. */
  listed: TripRecord[];
  loaded: boolean;
};

/**
 * Trip history. Refreshes on detection state changes (a trip ends) and when the app comes to
 * the front: a read made while the phone was still locked came back empty.
 */
export function useTrips(): TripsState & { refresh: () => Promise<void> } {
  const [state, setState] = useState<TripsState>({
    trips: [],
    listed: [],
    loaded: false,
  });
  const latest = useRef(0);
  const mounted = useRef(true);

  const refresh = useCallback(async () => {
    const run = ++latest.current;
    const trips = await CarCrumbDetection.listTrips(HISTORY_LIMIT).catch(() => [] as TripRecord[]);
    if (!mounted.current || run !== latest.current) return;
    setState({
      trips: sortTripsForHistory(trips),
      listed: trips,
      loaded: true,
    });
  }, []);

  useEffect(() => {
    mounted.current = true;
    const sub = CarCrumbDetection.addListener('onStateChange', () => void refresh());
    const appSub = AppState.addEventListener('change', (s) => {
      if (s === 'active') void refresh();
    });
    void refresh();
    return () => {
      mounted.current = false;
      sub.remove();
      appSub.remove();
    };
  }, [refresh]);

  return { ...state, refresh };
}

export type RouteState = { status: 'loading' } | { status: 'ready'; points: RoutePoint[] } | { status: 'error' };

/** Loads one trip's route when its page is pushed. Contains coordinates: never log. */
export function useTripRoute(tripId: number, loadRoute: (tripId: number) => Promise<RoutePoint[]>): RouteState {
  const [state, setState] = useState<RouteState>({ status: 'loading' });
  useEffect(() => {
    let active = true;
    setState({ status: 'loading' });
    loadRoute(tripId).then(
      (points) => active && setState({ status: 'ready', points }),
      () => active && setState({ status: 'error' }),
    );
    return () => {
      active = false;
    };
  }, [tripId, loadRoute]);
  return state;
}
