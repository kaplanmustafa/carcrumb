/** A point on a trip's route (mirrors the native RoutePoint; contains coordinates — never log). */
export type RouteCoordinate = { latitude: number; longitude: number };

export type MapCamera = { coordinates: RouteCoordinate; zoom: number };

const MIN_ZOOM = 3;
const MAX_ZOOM = 17;
/** Height / width of the flattest route map (320 pt high on the widest iPhone). */
const MAP_ASPECT = 0.85;
/** The pins and their titles need room at the edges. */
const PADDING = 1.4;

/**
 * Camera that frames the whole route: centre of the bounding box and a zoom level where both
 * spans fit, with room for the pins. expo-maps turns the zoom into 360 / 2^zoom degrees of
 * longitude across the map's width; how much latitude then fits depends on the map's shape.
 */
export function cameraForRoute(points: readonly RouteCoordinate[]): MapCamera | null {
  const valid = points.filter((p) => Number.isFinite(p.latitude) && Number.isFinite(p.longitude));
  if (valid.length === 0) return null;
  let minLat = Infinity;
  let maxLat = -Infinity;
  let minLon = Infinity;
  let maxLon = -Infinity;
  for (const p of valid) {
    minLat = Math.min(minLat, p.latitude);
    maxLat = Math.max(maxLat, p.latitude);
    minLon = Math.min(minLon, p.longitude);
    maxLon = Math.max(maxLon, p.longitude);
  }
  const centre = { latitude: (minLat + maxLat) / 2, longitude: (minLon + maxLon) / 2 };
  // A degree of latitude is 1 / cos(latitude) times as long on the map as a degree of longitude.
  const latAsLon = (maxLat - minLat) / Math.cos((centre.latitude * Math.PI) / 180) / MAP_ASPECT;
  const span = Math.max(maxLon - minLon, latAsLon) * PADDING;
  if (span <= 0) return { coordinates: centre, zoom: MAX_ZOOM - 1 };
  const zoom = Math.log2(360 / span);
  return { coordinates: centre, zoom: Math.min(MAX_ZOOM, Math.max(MIN_ZOOM, Math.floor(zoom * 10) / 10)) };
}
