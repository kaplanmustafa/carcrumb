/**
 * Maps on Apple MapKit (expo-maps; DECISIONS "Harita"). Lines and pins are drawn on the
 * device; CarCrumb sends no coordinates anywhere (map tiles come from Apple).
 * - RouteMap: a trip's route, read-only, optional highlighted point (split preview).
 * - ParkMap: the car's place on the home screen; a still picture (scrolling passes through),
 *   a tap or the corner button opens the full-screen map.
 * - RouteMapPage / ParkMapPage: the same as a full-screen page that can be moved and zoomed.
 * - PickPointMap: tap to choose a point (manual park correction); may show the user's own
 *   location dot so they can tap where they stand.
 */
import { AppleMaps } from 'expo-maps';
import { useState } from 'react';
import { processColor, StyleSheet } from 'react-native';

import type { MapCamera, RouteCoordinate } from '../features/trips/camera';
import { t } from '../i18n';
import { EmbeddedView, FullScreenDestination, type BarAction } from './components';
import { color, icon, size } from './tokens';
import { useForegroundValue, useIsForeground } from './useForegroundValue';

const LINE_WIDTH = 5;

type RouteProps = {
  points: readonly RouteCoordinate[];
  camera: MapCamera;
  /** Extra pin (e.g. the split point). */
  highlight?: RouteCoordinate;
};

/** Corner button that opens the full-screen map (also the way in for VoiceOver). */
const fullScreen = (onPress: (() => void) | undefined): BarAction | undefined =>
  onPress ? { label: t('map.fullScreen'), iconName: 'fullScreen', onPress } : undefined;

export function RouteMap({
  height = 'map',
  onOpen,
  ...route
}: RouteProps & { height?: keyof typeof size; /** Opens the full-screen map. */ onOpen?: () => void }) {
  return (
    <EmbeddedView height={height} corner={fullScreen(onOpen)}>
      <RouteView {...route} />
    </EmbeddedView>
  );
}

export function RouteMapPage({ value, title, points, camera }: { value: string; title: string } & RouteProps) {
  // Fixed when the page opens: a new camera would undo the user's panning.
  const [initial] = useState(camera);
  return (
    <FullScreenDestination value={value} title={title}>
      <RouteView points={points} camera={initial} />
    </FullScreenDestination>
  );
}

function RouteView({ points, camera, highlight }: RouteProps) {
  const line = processColor(color.status.driving) ?? undefined;
  const start = points[0];
  const end = points[points.length - 1];
  return (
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
  );
}

/** Follows `camera` only while the app is in the foreground. */
export function ParkMap({ camera, onPress }: { camera: MapCamera; onPress?: () => void }) {
  const shown = useForegroundValue(camera);
  if (!shown) return null;
  return (
    <EmbeddedView height="mapCompact" interactive={false} onPress={onPress} corner={fullScreen(onPress)}>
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

export function ParkMapPage({
  value,
  camera,
  onFixPark,
  showUserLocation,
}: {
  value: string;
  camera: MapCamera;
  onFixPark?: () => void;
  /** Only with location permission; the dot is drawn by MapKit on the device. */
  showUserLocation: boolean;
}) {
  // No map in the background: it might go on following the blue dot and load tiles during a drive.
  // The native map moves its camera only when the value really changes (a new park), so a refresh
  // does not undo the user's panning.
  const foreground = useIsForeground();
  return (
    <FullScreenDestination
      value={value}
      title={t('map.park')}
      action={onFixPark ? { label: t('park.fix'), iconName: 'edit', onPress: onFixPark } : undefined}>
      {foreground ? (
        <AppleMaps.View
          style={styles.fill}
          cameraPosition={camera}
          markers={[{ id: 'park', coordinates: camera.coordinates, title: t('map.park'), systemImage: icon.parked }]}
          properties={{ isMyLocationEnabled: showUserLocation, selectionEnabled: false }}
          uiSettings={{ myLocationButtonEnabled: showUserLocation, compassEnabled: true, togglePitchEnabled: false }}
        />
      ) : null}
    </FullScreenDestination>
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
  // No map in the background, see ParkMapPage. The picked point lives in the caller and stays.
  const foreground = useIsForeground();
  return (
    <EmbeddedView height={height}>
      {foreground ? (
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
      ) : null}
    </EmbeddedView>
  );
}

const styles = StyleSheet.create({
  fill: { flex: 1 },
});
