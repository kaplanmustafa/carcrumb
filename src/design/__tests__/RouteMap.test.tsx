/** Full-screen maps: camera stability, park change while open, user dot, tap on the small map. */
import type { ReactNode } from 'react';

import { all, flatten, type El } from '../../__testutils__/elementTree';
import { harness } from '../../__testutils__/hookHarness';

jest.mock('react', () => ({
  ...jest.requireActual('react'),
  ...require('../../__testutils__/hookHarness').harness.react,
}));
const mockApp = { state: 'active', listener: (_s: string): void => undefined };
jest.mock('react-native', () => ({
  AppState: {
    get currentState() {
      return mockApp.state;
    },
    addEventListener: (_n: string, fn: (s: string) => void) => {
      mockApp.listener = fn;
      return { remove: jest.fn() };
    },
  },
  processColor: () => 0,
  StyleSheet: { create: (s: unknown) => s },
}));
jest.mock('expo-maps', () => ({ AppleMaps: require('../../__testutils__/elementTree').stubComponents(['View']) }));
jest.mock('../components', () => require('../../__testutils__/elementTree').stubComponents(['EmbeddedView', 'FullScreenDestination']));
jest.mock('../tokens', () => ({ color: { status: {} }, icon: {}, size: {} }));

import { ParkMap, ParkMapPage, PickPointMap, RouteMap, RouteMapPage } from '../RouteMap';

const cam = (latitude: number) => ({ coordinates: { latitude, longitude: -40.0 }, zoom: 16 });
/** Renders until effects have settled. */
const settle = (page: () => ReactNode): El[] => {
  harness.render(page);
  harness.render(page);
  return flatten(harness.render(page));
};
const map = (els: El[]) => all(els, 'View')[0].props;

beforeEach(() => {
  harness.reset();
  mockApp.state = 'active';
});

it('trip map: a re-render with a new camera keeps the first one (panning is not undone)', () => {
  const points = [cam(41.0).coordinates, cam(41.01).coordinates];
  const first = cam(41.0);
  const page = (camera: typeof first) => settle(() => RouteMapPage({ value: 'trip-map:1', title: 'x', points, camera }));
  expect(map(page(first)).cameraPosition).toBe(first);
  expect(map(page(cam(41.05))).cameraPosition).toBe(first);
});

it('park map: a new park while open moves camera and pin; no map in the background', () => {
  const page = (lat: number) => {
    const camera = cam(lat);
    return settle(() => ParkMapPage({ value: 'park-map', camera, showUserLocation: true }));
  };
  const at = (lat: number) => ({ cameraPosition: cam(lat), markers: [{ id: 'park', coordinates: cam(lat).coordinates }] });
  expect(map(page(41.0))).toMatchObject(at(41.0));
  expect(map(page(41.02))).toMatchObject(at(41.02));
  mockApp.listener('background');
  expect(all(page(41.03), 'View')).toEqual([]);
  expect(all(page(41.03), 'FullScreenDestination')).toHaveLength(1); // the page itself stays
  mockApp.listener('active');
  expect(map(page(41.03))).toMatchObject(at(41.03));
});

it.each([true, false])('park map: user dot and its button follow the location permission (%s)', (showUserLocation) => {
  const camera = cam(41.0);
  const props = map(settle(() => ParkMapPage({ value: 'park-map', camera, showUserLocation })));
  expect(props).toMatchObject({
    properties: { isMyLocationEnabled: showUserLocation },
    uiSettings: { myLocationButtonEnabled: showUserLocation },
  });
});

it('small park map: hands the tap on and never shows the user dot', () => {
  const onPress = jest.fn();
  const camera = cam(41.0);
  const els = settle(() => ParkMap({ camera, onPress }));
  expect(all(els, 'EmbeddedView')[0].props).toMatchObject({ onPress, interactive: false });
  expect(map(els)).toMatchObject({ properties: { isMyLocationEnabled: false } });
});

it('small maps: a labelled corner button opens the full-screen map; none without an action', () => {
  const open = jest.fn();
  const camera = cam(41.0);
  const points = [camera.coordinates];
  const corner = (page: () => ReactNode) => all(settle(page), 'EmbeddedView')[0].props.corner;
  const button = { label: 'Tam ekran harita', iconName: 'fullScreen', onPress: open };
  expect(corner(() => ParkMap({ camera, onPress: open }))).toEqual(button);
  expect(corner(() => RouteMap({ points, camera, onOpen: open }))).toEqual(button);
  expect(corner(() => ParkMap({ camera }))).toBeUndefined();
  expect(corner(() => RouteMap({ points, camera }))).toBeUndefined();
});

it('park map page: "Park yerini düzelt" below the map', () => {
  const onFixPark = jest.fn();
  const camera = cam(41.0);
  const els = settle(() => ParkMapPage({ value: 'park-map', camera, showUserLocation: false, onFixPark }));
  expect(all(els, 'FullScreenDestination')[0].props.action).toEqual({ label: 'Park yerini düzelt', iconName: 'edit', onPress: onFixPark });
});

it('point-picking map: no map in the background, the picked point is back afterwards', () => {
  const picked = cam(41.01).coordinates;
  const page = () => settle(() => PickPointMap({ camera: cam(41.0), picked, onPick: jest.fn(), showUserLocation: true }));
  expect(map(page()).markers).toMatchObject([{ coordinates: picked }]);
  mockApp.listener('background');
  expect(all(page(), 'View')).toEqual([]);
  mockApp.listener('active');
  expect(map(page()).markers).toMatchObject([{ coordinates: picked }]);
});
