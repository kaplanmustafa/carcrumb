/**
 * Walking directions in the map app the user chose (DECISIONS "Yürüyüş rotası"): Apple Maps by
 * default, Google Maps as an option. The URL hands the park to that app; CarCrumb itself makes
 * no network request. It contains a raw coordinate: build it only to open it, never log it.
 */
import { Settings } from 'react-native';

export const DIRECTIONS_APPS = ['apple', 'google'] as const;
export type DirectionsApp = (typeof DIRECTIONS_APPS)[number];

/** NSUserDefaults (like permissions/asked.ts): a plain preference, no personal data. */
const KEY = 'carcrumb.directionsApp';

export function getDirectionsApp(): DirectionsApp {
  return Settings.get(KEY) === 'google' ? 'google' : 'apple';
}

export function setDirectionsApp(app: DirectionsApp): void {
  Settings.set({ [KEY]: app });
}

export function walkingDirectionsUrl(latitude: number, longitude: number, app: DirectionsApp): string | null {
  if (!Number.isFinite(latitude) || !Number.isFinite(longitude)) return null;
  if (Math.abs(latitude) > 90 || Math.abs(longitude) > 180) return null;
  // 6 decimals ≈ 0.1 m: enough for walking back to the car, no false precision.
  const point = `${latitude.toFixed(6)},${longitude.toFixed(6)}`;
  // Google "Maps URLs": free, no API key. Opens the Google Maps app, or the browser without it.
  return app === 'google'
    ? `https://www.google.com/maps/dir/?api=1&destination=${encodeURIComponent(point)}&travelmode=walking`
    : `maps://?daddr=${point}&dirflg=w`;
}
