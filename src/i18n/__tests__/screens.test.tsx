/**
 * Every main screen rendered in every language: no unfilled "{placeholder}", and outside
 * Turkish no Turkish source text leaks onto the screen. Design components are stubs; every
 * string handed to them (titles, labels, footers, texts, options) is checked.
 */
import { Fragment, isValidElement, type ReactElement, type ReactNode } from 'react';

import type { DecisionLogCode, Diagnostics, ParkingRecord, TripRecord } from '../../../modules/carcrumb-detection';
import { DecisionLogPage } from '../../features/diagnostics/DecisionLogPage';
import { DiagnosticsPage } from '../../features/diagnostics/DiagnosticsPage';
import { HomeScreen } from '../../features/home/HomeScreen';
import type { HomeData } from '../../features/home/useHomeData';
import { OnboardingScreen } from '../../features/permissions/OnboardingScreen';
import { ParkNotePage } from '../../features/parking/ParkNotePage';
import { noteProblem } from '../../features/parking/note';
import { SettingsPage } from '../../features/settings/SettingsPage';
import { AddTripPage, FixParkPage, SplitPage } from '../../features/trips/EditScreens';
import { HistoryPage, TripPage } from '../../features/trips/TripScreens';
import { dictionaries, LOCALES, setLocale, type AppLocale } from '..';
import { tr } from '../tr';

jest.mock('../../design/components', () =>
  require('../../__testutils__/elementTree').stubComponents([
    'ChoiceRow',
    'DateTimeRow',
    'Destination',
    'DestructiveButton',
    'DetailRow',
    'Disclosure',
    'EmptyState',
    'FlagRow',
    'InfoRow',
    'LinkRow',
    'NavLabel',
    'NavRow',
    'NumberField', 'NoteField',
    'PermissionScreen',
    'PrimaryButton',
    'RangeRow',
    'Screen',
    'SecondaryButton',
    'Section',
    'StatusLabel',
    'TimeRow',
    'ToggleRow',
    'Txt',
  ]),
);
jest.mock('../../design/RouteMap', () => require('../../__testutils__/elementTree').stubComponents(['RouteMap', 'ParkMap', 'PickPointMap']));

type El = ReactElement<Record<string, unknown> & { children?: ReactNode }>;
type Comp = ((props: unknown) => ReactNode) & { stub?: true };

/** Stub elements, expanding fragments and local function components (like elementTree.flatten). */
function flatten(node: ReactNode): El[] {
  if (Array.isArray(node)) return node.flatMap(flatten);
  if (!isValidElement(node)) return [];
  const el = node as El;
  if (el.type === Fragment) return flatten(el.props.children);
  const type = el.type as Comp;
  if (typeof type === 'function' && !type.stub) return flatten(type(el.props));
  return [el, ...flatten(el.props.children)];
}

/** Every string in a props value (strings, arrays, plain objects); elements are walked by flatten. */
function stringsIn(value: unknown): string[] {
  if (typeof value === 'string') return [value];
  if (Array.isArray(value)) return value.flatMap(stringsIn);
  if (value && typeof value === 'object' && !isValidElement(value) && !(value instanceof Date)) {
    return Object.values(value).flatMap(stringsIn);
  }
  return [];
}

const screenStrings = (node: ReactNode): string[] => flatten(node).flatMap((el) => stringsIn(el.props));

// ---- Synthetic data -------------------------------------------------------------------------

const MIN = 60_000;
const NOW = new Date(2026, 0, 8, 13, 5).getTime();
const trip = (over: Partial<TripRecord>): TripRecord => ({
  id: 5,
  startedAt: NOW - 40 * MIN,
  endedAt: NOW - 12 * MIN,
  status: 'confirmed',
  distanceMeters: 12_400,
  pendingParkNote: null,
  source: 'auto',
  ...over,
});
const park = (over: Partial<ParkingRecord>): ParkingRecord => ({
  id: 3,
  tripId: 5,
  latitude: 41.0,
  longitude: -40.0,
  accuracy: 60,
  confidence: 'low',
  parkedAt: NOW - 12 * MIN,
  source: 'auto',
  unlinked: false,
  note: null,
  ...over,
});
/** Every code that has a title. */
const logCodes = Object.keys(tr)
  .filter((k) => k.startsWith('log.code.'))
  .map((k) => k.slice('log.code.'.length) as DecisionLogCode);
const flags = <K extends string>(keys: readonly K[]) => Object.fromEntries(keys.map((k) => [k, true])) as Record<K, boolean>;
const diagnostics = (authorization: Diagnostics['location']['authorization']): Diagnostics => ({
  engine: {
    started: true,
    state: 'MAYBE_PARKED',
    gpsActive: false,
    gpsRequested: true,
    geofenceActive: true,
    restGeofenceActive: false,
    carLinkConnected: false,
    traceRecording: true,
  },
  carLink: { route: 'speaker', knownCarConnected: false },
  location: { authorization, servicesEnabled: true, accuracy: 'reduced' },
  serviceSession: flags([
    'authorizationDenied',
    'authorizationDeniedGlobally',
    'authorizationRestricted',
    'insufficientlyInUse',
    'serviceSessionRequired',
    'fullAccuracyDenied',
    'alwaysAuthorizationDenied',
    'authorizationRequestInProgress',
  ] as const),
  liveUpdates: flags(['stationary', 'locationUnavailable', 'accuracyLimited', 'insufficientlyInUse', 'serviceSessionRequired'] as const),
  motion: { available: true, authorization: 'denied' },
});
const home = (over: Partial<HomeData>): HomeData => ({
  loaded: true,
  state: 'PARKED',
  diagnostics: diagnostics('whenInUse'),
  parking: park({}),
  recentParkings: [park({}), park({ id: 2, confidence: 'high' }), park({ id: 1, unlinked: true })],
  trips: [trip({})],
  carSuggestion: { uid: 'u', name: 'Car Audio', trips: 3 },
  storeUnavailable: false,
  motionAsked: true,
  alwaysAsked: true,
  notifications: 'authorized',
  notificationsAsked: true,
  ...over,
});
const noop = () => {};
const actions = { onDirections: noop, onOpenSettings: noop, onAnswerCar: noop };
const navigation = {
  path: [],
  onPathChange: noop,
  destinations: null,
  historyValue: 'history',
  settingsValue: 'settings',
  fixParkValue: 'fixpark',
  addTripValue: 'addtrip',
  recentTrips: [trip({}), trip({ id: 4, status: 'uncertain' })],
};
const route = Array.from({ length: 5 }, (_, i) => ({ latitude: 41 + i / 1000, longitude: -40, timestamp: NOW - (40 - i * 7) * MIN }));
const editActions = { onSetConfirmed: noop, onDelete: noop, onMergeWithNext: noop };

const screens: [string, () => ReactNode][] = [
  ['home (estimated park, Always declined, car question)', () => HomeScreen({ data: home({}), actions, navigation })],
  ['home (manual park)', () => HomeScreen({ data: home({ parking: park({ source: 'manual', confidence: 'high' }) }), actions, navigation })],
  ['home (Possible parking)', () => HomeScreen({ data: home({ parking: park({ unlinked: true }) }), actions, navigation })],
  ['home (location off, no park)', () => HomeScreen({ data: home({ diagnostics: diagnostics('denied'), parking: null, state: 'IDLE' }), actions, navigation })],
  ['home (store locked)', () => HomeScreen({ data: home({ parking: null, storeUnavailable: true, state: 'DRIVING' }), actions, navigation })],
  ['history', () => HistoryPage({ trips: [trip({}), trip({ id: 4, status: 'uncertain' }), trip({ id: 3, source: 'manual' }), trip({ id: 2, status: 'recovered' }), trip({ id: 1, endedAt: null, status: 'open' })], loaded: true })],
  ['history (empty)', () => HistoryPage({ trips: [], loaded: true })],
  ['trip (uncertain, possible park, editable)', () => TripPage({ trip: trip({ status: 'uncertain' }), route: { status: 'ready', points: route }, edit: { next: trip({ id: 6, startedAt: NOW - 5 * MIN, endedAt: NOW }), actions: editActions, hasUnlinkedPark: true } })],
  ['trip (confirmed, editable)', () => TripPage({ trip: trip({}), route: { status: 'ready', points: [] }, edit: { next: null, actions: editActions } })],
  ['trip (manual)', () => TripPage({ trip: trip({ source: 'manual' }), route: { status: 'ready', points: [] }, edit: { next: null, actions: editActions } })],
  ['trip (loading)', () => TripPage({ trip: trip({}), route: { status: 'loading' } })],
  ['trip (error)', () => TripPage({ trip: trip({}), route: { status: 'error' } })],
  ['split', () => SplitPage({ trip: trip({}), route, index: 2, onIndexChange: noop, onSplit: noop })],
  ['split (short route)', () => SplitPage({ trip: trip({}), route: route.slice(0, 2), index: 1, onIndexChange: noop, onSplit: noop })],
  ['fix park', () => FixParkPage({ center: null, picked: { latitude: 41, longitude: -40 }, onPick: noop, onSave: noop, showUserLocation: true })],
  ['park note', () => ParkNotePage({ value: 'parknote:1', initial: '', problem: null, onChange: noop, onSave: noop })],
  ['park note (park not written yet)', () => ParkNotePage({ value: 'parknote-trip:1', initial: '', pending: true, problem: null, onChange: noop, onSave: noop })],
  ['park note (too long)', () => ParkNotePage({ value: 'parknote:1', initial: '', problem: noteProblem('x'.repeat(81)), onChange: noop, onSave: noop })],
  ['add trip', () => AddTripPage({ startedAt: NOW - 30 * MIN, endedAt: NOW, now: NOW, problem: null, onStartChange: noop, onEndChange: noop, onKmChange: noop, onSave: noop })],
  ['settings', () => SettingsPage({ directionsApp: 'google', onDirectionsAppChange: noop, retention: 'twelveMonths', onRetentionChange: noop, deleteStatus: 'idle', onDeleteHistory: noop, carDevices: [{ uid: 'a', name: 'Car Audio', decidedAt: NOW, isCar: true }, { uid: 'b', name: 'Headset', decidedAt: NOW, isCar: false }], onRemoveCarDevice: noop, parkNotifications: true, notificationAuth: 'denied', onParkNotificationsChange: noop, onOpenPrivacyPolicy: noop })],
  ['settings (loading, deleting)', () => SettingsPage({ directionsApp: 'apple', onDirectionsAppChange: noop, retention: null, onRetentionChange: noop, deleteStatus: 'failed', onDeleteHistory: noop, carDevices: 'failed', onRemoveCarDevice: noop, parkNotifications: false, notificationAuth: 'notDetermined', onParkNotificationsChange: noop, onOpenPrivacyPolicy: noop })],
  ...(['location', 'motion', 'always', 'notifications'] as const).map((step): [string, () => ReactNode] => [`onboarding ${step}`, () => OnboardingScreen({ step, onContinue: noop })]),
  ['diagnostics', () => DiagnosticsPage({ decisionLogValue: 'log', diagnostics: diagnostics('whenInUse'), traces: ['trace-1.jsonl'], probe: { current: ['carPlay', 'bluetoothA2DP', 'speaker'], ambient: [], inputs: null }, recording: { enabled: true, until: new Date(NOW) }, deleteFailed: true, onRefresh: noop, onShareTrace: noop, onProbe: noop, onSetRecording: noop, onDeleteTraces: noop })],
  ['decision log', () => DecisionLogPage({ log: logCodes.map((code) => ({ at: NOW, code, value: 40, limit: 60 })) })],
  ['decision log (empty)', () => DecisionLogPage({ log: [] })],
  ['decision log (failed)', () => DecisionLogPage({ log: 'failed' })],
  ['diagnostics (no engine)', () => DiagnosticsPage({ decisionLogValue: 'log', diagnostics: null, traces: ['t'], probe: 'failed', recording: { enabled: false }, deleteFailed: false, onRefresh: noop, onShareTrace: noop, onProbe: noop, onSetRecording: noop, onDeleteTraces: noop })],
];

const sourceValues = (l: AppLocale) =>
  new Set(Object.values(dictionaries[l]).flatMap((v) => (typeof v === 'string' ? [v] : (Object.values(v) as string[]))));
const trValues = sourceValues('tr');
// Turkish sentences only (labels like "CarPlay" or "{value} km" are the same in every language).
const turkishOnly = (l: AppLocale) => {
  const own = sourceValues(l);
  return (s: string) => trValues.has(s) && !own.has(s) && s !== tr['unit.meters'];
};

afterAll(() => setLocale('tr', 'tr-TR'));

describe.each(LOCALES)('%s', (l) => {
  beforeAll(() => setLocale(l));

  it.each(screens)('%s', (_name, render) => {
    const strings = screenStrings(render());
    expect(strings.length).toBeGreaterThan(0);
    expect(strings.filter((s) => /[{}]/.test(s))).toEqual([]);
    if (l !== 'tr') {
      expect(strings.filter(turkishOnly(l))).toEqual([]);
      // Letters only Turkish uses among our languages (ç and ö/ü occur in fr, pt, de).
      expect(strings.filter((s) => /[ğıİşĞŞ]/.test(s))).toEqual([]);
    }
  });
});
