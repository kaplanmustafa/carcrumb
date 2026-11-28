/**
 * App.tsx manual-edit wiring (runEdit, navigation path, pushed split / fix-park pages). Root is
 * rendered with the hook harness; destinations are read from the home element's navigation
 * prop. Screens and design components are stubs; the native module is mocked.
 */
import type { ReactElement, ReactNode } from 'react';

import type { TripRecord } from '../../../../modules/carcrumb-detection';
import { flush, harness } from '../../../__testutils__/hookHarness';

jest.mock('react', () => ({
  ...jest.requireActual('react'),
  ...require('../../../__testutils__/hookHarness').harness.react,
}));

const mockModule = {
  setTripConfirmed: jest.fn(),
  deleteTrip: jest.fn(),
  mergeTrips: jest.fn(),
  splitTrip: jest.fn(),
  setManualParking: jest.fn(),
  getTripRoute: jest.fn(),
  getRouteRetention: jest.fn(),
};
jest.mock('../../../../modules/carcrumb-detection', () => ({
  __esModule: true,
  get default() {
    return mockModule;
  },
}));
const mockAlert = { alert: jest.fn() };
jest.mock('react-native', () => ({
  get Alert() {
    return mockAlert;
  },
  Linking: { openURL: jest.fn(), openSettings: jest.fn() },
  Settings: { get: jest.fn(), set: jest.fn() },
}));

// Function declaration: hoisted, so the (hoisted) jest.mock factories can call it.
function mockStubs(names: string[]) {
  return require('../../../__testutils__/elementTree').stubComponents(names);
}
jest.mock('../../../design/components', () =>
  mockStubs([
    'Screen', 'Destination', 'Section', 'Txt', 'InfoRow', 'DetailRow', 'NavRow', 'NavLabel', 'EmptyState',
    'PrimaryButton', 'DestructiveButton', 'RangeRow', 'ChoiceRow',
  ]),
);
jest.mock('../../../design/RouteMap', () => mockStubs(['RouteMap', 'PickPointMap']));
jest.mock('../../home/HomeScreen', () => mockStubs(['HomeScreen']));
jest.mock('../../permissions/OnboardingScreen', () => mockStubs(['OnboardingScreen']));
jest.mock('../../preview/DesignPreview', () => ({ ...mockStubs(['DesignPreview']), requestedPreview: () => null }));
jest.mock('../../diagnostics/DiagnosticsPage', () => ({ ...mockStubs(['DiagnosticsPage']), DIAGNOSTICS: 'diagnostics' }));
jest.mock('../../diagnostics/useDiagnostics', () => ({ useDiagnostics: jest.fn(), shareTrace: jest.fn() }));
jest.mock('../../settings/SettingsPage', () => ({ ...mockStubs(['SettingsPage']), SETTINGS: 'settings' }));

const mockHome = {
  data: {
    loaded: true,
    state: 'IDLE',
    diagnostics: null as unknown,
    parking: null,
    recentParkings: [],
    trips: [],
    storeUnavailable: false,
    motionAsked: true,
    alwaysAsked: true,
  },
  refresh: jest.fn(),
};
jest.mock('../../home/useHomeData', () => ({ useHomeData: () => mockHome }));

const mockHistory = { trips: [] as TripRecord[], listed: [] as TripRecord[], loaded: true, refresh: jest.fn() };
const mockUseTripRoute = jest.fn();
jest.mock('../useTrips', () => ({ useTrips: () => mockHistory, useTripRoute: (...a: unknown[]) => mockUseTripRoute(...a) }));

import App from '../../../../App';

type El = ReactElement<Record<string, unknown> & { children?: ReactNode }>;
type Nav = { path: string[]; onPathChange: (p: string[]) => void; destinations: El };

const t0 = Date.UTC(2026, 10, 28, 9, 0);
const trip = (id: number, startMin: number, over: Partial<TripRecord> = {}): TripRecord => ({
  id,
  startedAt: t0 + startMin * 60_000,
  endedAt: t0 + (startMin + 10) * 60_000,
  status: 'confirmed',
  distanceMeters: 1000,
  ...over,
});
const result = (tripId: number | null) => ({ tripId, currentParking: null, currentParkingChanged: false });

const kids = (el: El): El[] => ([] as unknown[]).concat(el.props.children ?? []).flat(Infinity).filter(Boolean) as El[];

function root(path: string[]) {
  const Root = (App() as El).type as () => El;
  const render = () => harness.render(Root);
  const nav = () => render().props.navigation as Nav;
  nav().onPathChange(path);
  nav(); // let the render-time path pruning settle
  return { nav, home: () => render() };
}

/** The destination element whose props satisfy `pick`. */
const destination = (nav: Nav, pick: (p: Record<string, unknown>) => boolean) => kids(nav.destinations).find((e) => pick(e.props));

beforeEach(() => {
  harness.reset();
  jest.clearAllMocks();
  mockHome.data.diagnostics = null;
  mockHistory.trips = [trip(7, 120), trip(6, 60), trip(5, 0)];
  mockHistory.listed = mockHistory.trips;
  mockUseTripRoute.mockReturnValue({ status: 'loading' });
});

describe('navigation path', () => {
  it('trip and split pages of trips that no longer exist are dropped', () => {
    mockHistory.trips = mockHistory.listed = [trip(6, 60)];
    expect(root(['history', 'trip:5', 'split:5', 'trip:6']).nav().path).toEqual(['history', 'trip:6']);
  });

  it('a pushed trip gets the merge target by store list order and the edit actions', () => {
    const { nav } = root(['history', 'trip:5']);
    const pushed = destination(nav(), (p) => 'next' in p);
    expect((pushed?.props.trip as TripRecord).id).toBe(5);
    expect((pushed?.props.next as TripRecord).id).toBe(6);
    expect(pushed?.props.actions).toEqual(
      expect.objectContaining({ onSetConfirmed: expect.any(Function), onDelete: expect.any(Function) }),
    );
  });
});

describe('runEdit', () => {
  const actionsOf = (nav: Nav) => destination(nav, (p) => 'actions' in p)!.props.actions as {
    onSetConfirmed: (t: TripRecord, c: boolean) => void;
    onDelete: (t: TripRecord) => void;
    onMergeWithNext: (t: TripRecord, n: TripRecord) => void;
  };

  it('confirm / unconfirm: native call, then home and history refresh, no alert', async () => {
    mockModule.setTripConfirmed.mockResolvedValue(result(5));
    const { nav } = root(['history', 'trip:5']);
    actionsOf(nav()).onSetConfirmed(trip(5, 0), false);
    expect(mockModule.setTripConfirmed).toHaveBeenCalledWith(5, false);
    await flush();
    expect(mockHome.refresh).toHaveBeenCalledTimes(1);
    expect(mockHistory.refresh).toHaveBeenCalledTimes(1);
    expect(mockAlert.alert).not.toHaveBeenCalled();
    expect(nav().path).toEqual(['history', 'trip:5']);
  });

  it('delete: its trip and split pages leave the stack, others stay', async () => {
    mockModule.deleteTrip.mockResolvedValue(result(5));
    const { nav } = root(['history', 'trip:6', 'trip:5', 'split:5']);
    actionsOf(nav()).onDelete(trip(5, 0));
    await flush();
    expect(nav().path).toEqual(['history', 'trip:6']);
  });

  it('merge: the stack shows the merged trip (the later id)', async () => {
    mockModule.mergeTrips.mockResolvedValue(result(6));
    const { nav } = root(['history', 'trip:5']);
    actionsOf(nav()).onMergeWithNext(trip(5, 0), trip(6, 60));
    expect(mockModule.mergeTrips).toHaveBeenCalledWith(5, 6);
    await flush();
    expect(nav().path).toEqual(['history', 'trip:6']);
  });

  it('a rejected edit: Turkish alert, path unchanged, data still refreshed', async () => {
    mockModule.mergeTrips.mockRejectedValue({ code: 'ERR_TRIPS_NOT_ADJACENT', message: 'native text' });
    const { nav } = root(['history', 'trip:5']);
    actionsOf(nav()).onMergeWithNext(trip(5, 0), trip(6, 60));
    await flush();
    expect(mockAlert.alert).toHaveBeenCalledWith('Düzeltme yapılamadı', 'Bu iki yolculuk ardışık değil; birleştirilemez.');
    expect(nav().path).toEqual(['history', 'trip:5']);
    expect(mockHome.refresh).toHaveBeenCalledTimes(1);
    expect(mockHistory.refresh).toHaveBeenCalledTimes(1);
  });

  it('unknown rejection: generic text, never the raw error', async () => {
    mockModule.deleteTrip.mockRejectedValue(new Error('SQLITE_FULL /private/var/mobile/…'));
    const { nav } = root(['history', 'trip:5']);
    actionsOf(nav()).onDelete(trip(5, 0));
    await flush();
    expect(mockAlert.alert).toHaveBeenCalledWith('Düzeltme yapılamadı', 'Düzeltme uygulanamadı.');
  });
});

describe('split page', () => {
  const splitEl = (nav: Nav) => destination(nav, (p) => typeof p.onSplit === 'function')!;

  it('splitting goes back to the history list', async () => {
    mockModule.splitTrip.mockResolvedValue(result(8));
    const { nav } = root(['history', 'trip:5', 'split:5']);
    (splitEl(nav()).props.onSplit as (t: TripRecord, i: number) => void)(trip(5, 0), 3);
    expect(mockModule.splitTrip).toHaveBeenCalledWith(5, 3);
    await flush();
    expect(nav().path).toEqual(['history']);
  });

  it('PushedSplit starts in the middle of the loaded route and follows the slider', () => {
    const { nav } = root(['history', 'split:5']);
    const el = splitEl(nav());
    const PushedSplit = el.type as (p: unknown) => El;
    harness.reset();
    const points = Array.from({ length: 7 }, (_, i) => ({ latitude: 41.0 + i * 0.001, longitude: -40.0, accuracy: 5, timestamp: t0 + i }));
    mockUseTripRoute.mockReturnValue({ status: 'ready', points });
    const page = () => harness.render(() => PushedSplit(el.props)).props as { route: unknown[]; index: number; onIndexChange: (i: number) => void };
    expect(page()).toMatchObject({ route: points, index: 3 });
    page().onIndexChange(5);
    expect(page().index).toBe(5);
  });

  it('passes the route load state so the page does not claim "not enough route" while loading', () => {
    const { nav } = root(['history', 'split:5']);
    const el = splitEl(nav());
    harness.reset();
    mockUseTripRoute.mockReturnValue({ status: 'loading' });
    const props = harness.render(() => (el.type as (p: unknown) => El)(el.props)).props as { status: string };
    expect(props.status).toBe('loading');
  });
});

describe('fix park page', () => {
  const fixEl = (nav: Nav) => destination(nav, (p) => 'showUserLocation' in p)!;

  it('saving a manual park returns to the home screen', async () => {
    mockModule.setManualParking.mockResolvedValue(result(7));
    const { nav } = root(['fixpark']);
    (fixEl(nav()).props.onSave as (p: { latitude: number; longitude: number }) => void)({ latitude: 41.02, longitude: -40.02 });
    expect(mockModule.setManualParking).toHaveBeenCalledWith(41.02, -40.02);
    await flush();
    expect(nav().path).toEqual([]);
  });

  it('a refused manual park (trip in progress) keeps the page and alerts', async () => {
    mockModule.setManualParking.mockRejectedValue({ code: 'ERR_TRIP_OPEN' });
    const { nav } = root(['fixpark']);
    (fixEl(nav()).props.onSave as (p: { latitude: number; longitude: number }) => void)({ latitude: 41.02, longitude: -40.02 });
    await flush();
    expect(mockAlert.alert).toHaveBeenCalledWith('Düzeltme yapılamadı', expect.stringContaining('Süren bir yolculuk'));
    expect(nav().path).toEqual(['fixpark']);
  });

  it.each([
    ['whenInUse', true],
    ['always', true],
    ['denied', false],
  ])('location %s → user dot %s', (authorization, shown) => {
    mockHome.data.diagnostics = {
      location: { authorization, servicesEnabled: true },
      motion: { authorization: 'authorized', available: true },
    };
    const { nav } = root(['fixpark']);
    expect(fixEl(nav()).props.showUserLocation).toBe(shown);
  });

  it('PushedFixPark: nothing picked at first; a tap is kept as the picked point', () => {
    const { nav } = root(['fixpark']);
    const el = fixEl(nav());
    harness.reset();
    const page = () => harness.render(() => (el.type as (p: unknown) => El)(el.props)).props as {
      picked: unknown;
      onPick: (p: unknown) => void;
      center: unknown;
    };
    expect(page().picked).toBeNull();
    const center = page().center;
    page().onPick({ latitude: 41.03, longitude: -40.03 });
    expect(page().picked).toEqual({ latitude: 41.03, longitude: -40.03 });
    // The camera does not follow the tap.
    expect(page().center).toEqual(center);
  });
});
