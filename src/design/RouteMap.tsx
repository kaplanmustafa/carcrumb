/**
 * Maps on Apple MapKit (expo-maps; DECISIONS "Harita"). Lines and pins are drawn on the
 * device; CarCrumb sends no coordinates anywhere (map tiles come from Apple).
 * - RouteMap: a trip's route, read-only, optional highlighted point (split preview).
 * - ParkMap: the car's place on the home screen; a still picture (scrolling passes through).
 * - PickPointMap: tap to choose a point (manual park correction); may show the user's own
 *   location dot so they can tap where they stand.
 */
import { AppleMaps } from 'expo-maps';
import { processColor, StyleSheet } from 'react-native';

import type { MapCamera, RouteCoordinate } from '../features/trips/camera';
import { t } from '../i18n';
import { EmbeddedView } from './components';
import { color, icon, size } from './tokens';
import { useForegroundValue } from './useForegroundValue';

const LINE_WIDTH = 5;

export function RouteMap({
  points,
  camera,
  highlight,
  height = 'map',
}: {
  points: readonly RouteCoordinate[];
  camera: MapCamera;
  /** Extra pin (e.g. the split point). */
  highlight?: RouteCoordinate;
  height?: keyof typeof size;
}) {
  const line = processColor(color.status.driving) ?? undefined;
  const start = points[0];
  const end = points[points.length - 1];
  return (
    <EmbeddedView height={height}>
      <AppleMaps.View
        style={styles.fill}
        cameraPosition={camera}
        polylines={points.length > 1 ? [{ coordinates: [...points], color: line, width: LINE_WIDTH }] : []}
        markers={[
          ...(start ? [{ id: 'start', coordinates: start, title: t('map.start'), systemImage: icon.car }] : []),
          ...(end && points.length > 1 ? [{ id: 'end', coordinates: end, title: t('map.end'), systemImage: icon.parked }] : []),
          ...(highlight ? [{ id: 'highlight', coordinates: highlight, title: t('map.splitPoint'), systemImage: icon.split }] : []),
        ]}
        properties={{ isMyLocationEnabled: false, selectionEnabled: false }}
        uiSettings={{ myLocationButtonEnabled: false, compassEnabled: false, togglePitchEnabled: false }}
      />
    </EmbeddedView>
  );
}

/** Follows `camera` only while the app is in the foreground. */
export function ParkMap({ camera }: { camera: MapCamera }) {
  const shown = useForegroundValue(camera);
  if (!shown) return null;
  return (
    <EmbeddedView height="mapCompact" interactive={false}>
      <AppleMaps.View
        style={styles.fill}
        cameraPosition={shown}
        markers={[{ id: 'park', coordinates: shown.coordinates, title: t('map.park'), systemImage: icon.parked }]}
        properties={{ isMyLocationEnabled: false, selectionEnabled: false }}
        uiSettings={{ myLocationButtonEnabled: false, compassEnabled: false, togglePitchEnabled: false }}
      />
    </EmbeddedView>
  );
}

export function PickPointMap({
  camera,
  picked,
  onPick,
  showUserLocation,
  height = 'map',
}: {
  camera: MapCamera;
  picked: RouteCoordinate | null;
  onPick: (point: RouteCoordinate) => void;
  /** Only with location permission; the dot is drawn by MapKit on the device. */
  showUserLocation: boolean;
  height?: keyof typeof size;
}) {
  return (
    <EmbeddedView height={height}>
      <AppleMaps.View
        style={styles.fill}
        cameraPosition={camera}
        markers={picked ? [{ id: 'picked', coordinates: picked, title: t('map.park'), systemImage: icon.parked }] : []}
        onMapClick={(e) => {
          const { latitude, longitude } = e.coordinates;
          if (typeof latitude === 'number' && typeof longitude === 'number') onPick({ latitude, longitude });
        }}
        properties={{ isMyLocationEnabled: showUserLocation, selectionEnabled: false }}
        uiSettings={{ myLocationButtonEnabled: showUserLocation, compassEnabled: false, togglePitchEnabled: false }}
      />
    </EmbeddedView>
  );
}

const styles = StyleSheet.create({
  fill: { flex: 1 },
});
