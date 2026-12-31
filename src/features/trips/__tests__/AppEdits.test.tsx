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
  setParkingNote: jest.fn(),
  setTripParkingNote: jest.fn(),
  addManualTrip: jest.fn(),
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
    'PrimaryButton', 'DestructiveButton', 'RangeRow', 'ChoiceRow', 'DateTimeRow', 'NumberField', 'NoteField',
  ]),
);
jest.mock('../../../design/RouteMap', () => mockStubs(['RouteMap', 'PickPointMap', 'ParkMapPage', 'RouteMapPage']));
jest.mock('../../home/HomeScreen', () => ({ ...mockStubs(['HomeScreen']), PARK_MAP: 'park-map' }));
jest.mock('../../permissions/OnboardingScreen', () => mockStubs(['OnboardingScreen']));
jest.mock('../../preview/DesignPreview', () => ({ ...mockStubs(['DesignPreview']), requestedPreview: () => null }));
jest.mock('../../diagnostics/DiagnosticsPage', () => ({ ...mockStubs(['DiagnosticsPage']), DIAGNOSTICS: 'diagnostics' }));
jest.mock('../../diagnostics/useDiagnostics', () => ({ useDiagnostics: jest.fn(), useDiagnosticsTools: jest.fn(), shareTrace: jest.fn() }));
jest.mock('../../settings/SettingsPage', () => ({ ...mockStubs(['SettingsPage']), SETTINGS: 'settings' }));

const mockHome = {
  data: {
    loaded: true,
    state: 'IDLE',
    diagnostics: null as unknown,
    parking: null,
    recentParkings: [],
    trips: [],
    carSuggestion: null,
    storeUnavailable: false,
    motionAsked: true,
    alwaysAsked: true,
  },
  refresh: jest.fn(),
};
jest.mock('../../home/useNow', () => ({ useNow: () => 0 }));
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
  pendingParkNote: null,
  source: 'auto',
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

  it('full-screen maps: dropped with their trip or park, otherwise shown', () => {
    mockHistory.trips = mockHistory.listed = [trip(6, 60)];
    expect(root(['trip-map:5', 'trip-map:6', 'park-map']).nav().path).toEqual(['trip-map:6']);
    harness.reset();
    mockHome.data.parking = { id: 1, latitude: 41.0, longitude: -40.0 } as never;
    const nav = root(['park-map']).nav();
    expect(nav.path).toEqual(['park-map']);
    expect(destination(nav, (p) => p.value === 'park-map')?.props).toMatchObject({
      camera: { coordinates: { latitude: 41.0, longitude: -40.0 } },
      showUserLocation: false,
    });
    mockHome.data.parking = null;
  });

  it('the park map leads to the correction page, the trip page to its map, each once', () => {
    mockHome.data.parking = { id: 1, latitude: 41.0, longitude: -40.0 } as never;
    try {
      const { nav } = root(['park-map']);
      const fix = destination(nav(), (p) => p.value === 'park-map')!.props.onFixPark as () => void;
      fix();
      fix();
      expect(nav().path).toEqual(['park-map', 'fixpark']);
      nav().onPathChange(['history', 'trip:5']);
      const open = destination(nav(), (p) => 'onOpenMap' in p)!.props.onOpenMap as () => void;
      open();
      open();
      expect(nav().path).toEqual(['history', 'trip:5', 'trip-map:5']);
    } finally {
      mockHome.data.parking = null;
    }
  });

  it('open full-screen maps: a new park moves the map, a removed park or trip closes only its map', () => {
    const parkAt = (id: number, latitude: number) => ({ id, latitude, longitude: -40.0 }) as never;
    mockHome.data.parking = parkAt(1, 41.0);
    try {
      const { nav } = root(['park-map']);
      mockHome.data.parking = parkAt(2, 41.02);
      expect(destination(nav(), (p) => p.value === 'park-map')?.props).toMatchObject({ camera: { coordinates: { latitude: 41.02 } } });
      mockHome.data.parking = null;
      expect(destination(nav(), (p) => p.value === 'park-map')).toBeUndefined();
      expect(nav().path).toEqual([]);

      nav().onPathChange(['history', 'trip:5', 'trip-map:5']);
      expect(nav().path).toEqual(['history', 'trip:5', 'trip-map:5']);
      mockHistory.trips = mockHistory.listed = [trip(7, 120), trip(6, 60)];
      nav();
      expect(nav().path).toEqual(['history']);
    } finally {
      mockHome.data.parking = null;
    }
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
    expect(mockModule.setManualParking).toHaveBeenCalledWith(41.02, -40.02, null);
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
    ['whenInUse', true, true],
    ['always', true, true],
    ['always', false, false],
    ['denied', true, false],
  ])('location %s, services %s → user dot %s', (authorization, servicesEnabled, shown) => {
    mockHome.data.diagnostics = {
      location: { authorization, servicesEnabled },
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

describe('park note page', () => {
  const parkOf = (id: number, note: string | null = null) => ({ id, note, latitude: 41.0, longitude: -40.0 }) as never;
  const noteEl = (nav: Nav) => destination(nav, (p) => 'pending' in p);
  type NoteProps = { value: string; initial: string; problem: string | null; onChange: (t: string) => void; onSave: () => void };
  const notePage = (nav: Nav) => {
    const el = noteEl(nav)!;
    harness.reset();
    return () => harness.render(() => (el.type as (p: unknown) => El)(el.props)).props as NoteProps;
  };
  type Save = (note: string | null) => Promise<void>;
  afterEach(() => {
    mockHome.data.parking = null;
  });

  it('only for the current park: a new park closes the page', () => {
    mockHome.data.parking = parkOf(3);
    const { nav } = root(['parknote:3']);
    expect(nav().path).toEqual(['parknote:3']);
    mockHome.data.parking = parkOf(4);
    expect(noteEl(nav())).toBeUndefined();
    expect(nav().path).toEqual([]);
  });

  it('a trip that begins while the page is open closes it', () => {
    mockHome.data.parking = parkOf(3);
    const { nav } = root(['parknote:3']);
    try {
      mockHome.data.state = 'MAYBE_PARKED';
      expect(noteEl(nav())).toBeUndefined();
      expect(nav().path).toEqual([]);
    } finally {
      mockHome.data.state = 'IDLE';
    }
  });

  it('starts with the stored note, saves one trimmed line once, blocks a long one', () => {
    mockModule.setParkingNote.mockReturnValue(new Promise(() => undefined));
    mockHome.data.parking = parkOf(3, 'B1');
    const page = notePage(root(['parknote:3']).nav());
    expect(page()).toMatchObject({ value: 'parknote:3', initial: 'B1', problem: null });
    page().onChange('x'.repeat(81));
    expect(page().problem).toContain('80');
    page().onSave();
    expect(mockModule.setParkingNote).not.toHaveBeenCalled();
    page().onChange(' B2, 47 ');
    page().onSave();
    expect(page().problem).toBe('Kaydediliyor…');
    page().onSave();
    expect(mockModule.setParkingNote.mock.calls).toEqual([[3, 'B2, 47']]);
  });

  it('saved: refreshes, then closes only its own page', async () => {
    mockModule.setParkingNote.mockResolvedValue(undefined);
    mockHome.data.parking = parkOf(3);
    const { nav } = root(['parknote:3']);
    void (noteEl(nav())!.props.onSave as Save)(null);
    expect(mockModule.setParkingNote).toHaveBeenCalledWith(3, null);
    await flush();
    expect(mockHome.refresh).toHaveBeenCalledTimes(1);
    expect(nav().path).toEqual([]);
  });

  it('rejected: own text, the page (and the typed text) stays', async () => {
    mockModule.setParkingNote.mockRejectedValue({ code: 'ERR_STORE', message: 'B2 mavi kolon' });
    mockHome.data.parking = parkOf(3);
    const { nav } = root(['parknote:3']);
    void (noteEl(nav())!.props.onSave as Save)('B2');
    await flush();
    expect(mockAlert.alert).toHaveBeenCalledWith('Not kaydedilemedi', 'Bir sorun oluştu, sonra tekrar dene.');
    expect(nav().path).toEqual(['parknote:3']);
  });
});

describe('note of the park being made', () => {
  const openTrip = (note: string | null = null) => trip(9, 200, { endedAt: null, status: 'open', pendingParkNote: note });
  const pageEl = (nav: Nav) => destination(nav, (p) => 'pending' in p);
  const set = (over: object) => Object.assign(mockHome.data, over);
  beforeEach(() => set({ state: 'MAYBE_PARKED', trips: [openTrip('B1')] }));
  afterEach(() => set({ state: 'IDLE', trips: [], parking: null, recentParkings: [] }));

  it('is saved for the trip, also when its park was written while typing', async () => {
    mockModule.setTripParkingNote.mockResolvedValue(undefined);
    const { nav } = root(['parknote-trip:9']);
    expect(pageEl(nav())!.props).toMatchObject({ pending: true, note: 'B1' });
    const written = { id: 4, tripId: 9, note: 'B1', latitude: 41.0, longitude: -40.0 };
    set({ state: 'PARKED', trips: [trip(9, 200)], parking: written, recentParkings: [written] });
    expect(pageEl(nav())!.props).toMatchObject({ value: 'parknote-trip:9', pending: false });
    expect(nav().path).toEqual(['parknote-trip:9']);
    void (pageEl(nav())!.props.onSave as (n: string | null) => Promise<void>)('B2');
    expect(mockModule.setTripParkingNote).toHaveBeenCalledWith(9, 'B2');
    expect(mockModule.setParkingNote).not.toHaveBeenCalled();
    await flush();
    expect(nav().path).toEqual([]);
  });

  it('stays while the phone reports driving, closes when the trip ends without a park', () => {
    for (const [next, path] of [[{ state: 'DRIVING' }, ['parknote-trip:9']], [{ state: 'IDLE', trips: [trip(9, 200)] }, []]] as const) {
      harness.reset();
      set({ state: 'MAYBE_PARKED', trips: [openTrip()] });
      const { nav } = root(['parknote-trip:9']);
      expect(nav().path).toEqual(['parknote-trip:9']);
      set(next);
      nav();
      expect(nav().path).toEqual(path);
    }
  });
});

describe('konumsuz mod: add trip, then pin', () => {
  type AddProps = {
    startedAt: number;
    endedAt: number;
    problem: string | null;
    onStartChange: (ms: number) => void;
    onEndChange: (ms: number) => void;
    onKmChange: (t: string) => void;
    onSave: () => void;
  };
  const addEl = (nav: Nav) => destination(nav, (p) => 'trips' in p && 'onSave' in p)!;
  /** Renders PushedAddTrip on its own (fresh harness) and returns a props getter. */
  const addPage = (nav: Nav) => {
    const el = addEl(nav);
    harness.reset();
    return () => harness.render(() => (el.type as (p: unknown) => El)(el.props)).props as AddProps;
  };

  it('the form starts as a valid 30 min trip ending now; km text is parsed on save', () => {
    // Stays pending: this test renders PushedAddTrip alone, Root's state is gone.
    mockModule.addManualTrip.mockReturnValue(new Promise(() => undefined));
    const { nav } = root(['addtrip']);
    const page = addPage(nav());
    expect(page().endedAt - page().startedAt).toBe(30 * 60_000);
    expect(page().problem).toBeNull();
    page().onKmChange('12,5');
    page().onSave();
    expect(mockModule.addManualTrip).toHaveBeenCalledWith(page().startedAt, page().endedAt, 12_500);
  });

  it('an invalid form shows the problem and does not save', () => {
    const { nav } = root(['addtrip']);
    const page = addPage(nav());
    page().onEndChange(page().startedAt - 60_000);
    expect(page().problem).toMatch(/sonra/);
    page().onSave();
    expect(mockModule.addManualTrip).not.toHaveBeenCalled();
  });

  it('newest trip: saved with km in metres, then straight to its pin page', async () => {
    mockModule.addManualTrip.mockResolvedValue(result(42));
    const { nav } = root(['addtrip']);
    const save = addEl(nav()).props.onSave as (f: { startedAt: number; endedAt: number; distanceMeters: number | null }) => void;
    save({ startedAt: t0 + 500 * 60_000, endedAt: t0 + 530 * 60_000, distanceMeters: 12_500 });
    expect(mockModule.addManualTrip).toHaveBeenCalledWith(t0 + 500 * 60_000, t0 + 530 * 60_000, 12_500);
    await flush();
    expect(nav().path).toEqual(['fixpark:42']);
  });

  it('a trip placed between older ones opens its trip page instead', async () => {
    mockModule.addManualTrip.mockResolvedValue(result(42));
    mockHistory.trips = mockHistory.listed = [trip(7, 120), trip(6, 60), trip(5, 0), trip(42, 30)];
    const { nav } = root(['addtrip']);
    (addEl(nav()).props.onSave as (f: unknown) => void)({ startedAt: t0 + 30 * 60_000, endedAt: t0 + 40 * 60_000, distanceMeters: null });
    await flush();
    expect(nav().path).toEqual(['history', 'trip:42']);
  });

  it('the pin page after adding binds the pin to that trip and is titled "işaretle"', async () => {
    mockHistory.trips = mockHistory.listed = [trip(42, 200), ...mockHistory.trips];
    mockModule.setManualParking.mockResolvedValue(result(42));
    const { nav } = root(['fixpark:42']);
    const fix = destination(nav(), (p) => 'showUserLocation' in p)!;
    expect(fix.props.title).toBe('Park yerini işaretle');
    (fix.props.onSave as (p: { latitude: number; longitude: number }) => void)({ latitude: 41.02, longitude: -40.02 });
    expect(mockModule.setManualParking).toHaveBeenCalledWith(41.02, -40.02, 42);
    await flush();
    expect(nav().path).toEqual([]);
  });

  it('a pin page of a trip that no longer exists is dropped', () => {
    expect(root(['fixpark:99']).nav().path).toEqual([]);
  });
});

// QA (PR #6): edge cases of the add-trip → pin navigation.
describe('konumsuz mod: add trip navigation edge cases (QA)', () => {
  const save = (nav: Nav) =>
    destination(nav, (p) => 'trips' in p && 'onSave' in p)!.props.onSave as (f: {
      startedAt: number;
      endedAt: number;
      distanceMeters: number | null;
    }) => void;

  // Regression (found in QA): onDone used to set the path before history.refresh() landed, so
  // the render-time pruning dropped 'fixpark:42' / 'trip:42' (stale list without 42). Here
  // history.refresh behaves like the real one: the new trip appears only after a tick.
  const refreshAdds = (added: TripRecord) =>
    mockHistory.refresh.mockImplementation(async () => {
      await Promise.resolve();
      mockHistory.trips = mockHistory.listed = [added, ...mockHistory.listed];
    });
  afterEach(() => mockHistory.refresh.mockReset());

  it('newest trip: the pin page survives the render after the history refresh', async () => {
    mockModule.addManualTrip.mockResolvedValue(result(42));
    refreshAdds(trip(42, 500));
    const { nav } = root(['addtrip']);
    save(nav())({ startedAt: t0 + 500 * 60_000, endedAt: t0 + 530 * 60_000, distanceMeters: null });
    await flush();
    nav(); // render-time pruning
    expect(nav().path).toEqual(['fixpark:42']);
  });

  it('not newest: the trip page survives the render after the history refresh', async () => {
    mockModule.addManualTrip.mockResolvedValue(result(42));
    refreshAdds(trip(42, 30));
    const { nav } = root(['addtrip']);
    save(nav())({ startedAt: t0 + 30 * 60_000, endedAt: t0 + 40 * 60_000, distanceMeters: null });
    await flush();
    nav();
    expect(nav().path).toEqual(['history', 'trip:42']);
  });

  it('user went back before the save resolved: path left alone, no pin page', async () => {
    let resolve: (v: unknown) => void = () => undefined;
    mockModule.addManualTrip.mockReturnValue(new Promise((r) => (resolve = r)));
    const { nav } = root(['addtrip']);
    save(nav())({ startedAt: t0 + 500 * 60_000, endedAt: t0 + 530 * 60_000, distanceMeters: null });
    nav().onPathChange(['history']);
    resolve(result(42));
    await flush();
    expect(nav().path).toEqual(['history']);
  });

  it('overlap refused natively: Turkish alert, still on the add page', async () => {
    mockModule.addManualTrip.mockRejectedValue(Object.assign(new Error('x'), { code: 'ERR_TRIP_OVERLAP' }));
    const { nav } = root(['addtrip']);
    save(nav())({ startedAt: t0 + 500 * 60_000, endedAt: t0 + 530 * 60_000, distanceMeters: null });
    await flush();
    expect(mockAlert.alert).toHaveBeenCalledWith('Düzeltme yapılamadı', 'Bu saatlerde kayıtlı başka bir yolculuk var.');
    expect(nav().path).toEqual(['addtrip']);
  });

  // Regression (found in QA): without an in-flight guard the second call came back as
  // ERR_TRIP_OVERLAP, an error alert right after a successful save.
  it('a double tap on Kaydet saves once', () => {
    mockModule.addManualTrip.mockReturnValue(new Promise(() => undefined));
    const { nav } = root(['addtrip']);
    const el = destination(nav(), (p) => 'trips' in p && 'onSave' in p)!;
    harness.reset();
    const page = () =>
      harness.render(() => (el.type as (p: unknown) => El)(el.props)).props as { onSave: () => void; problem: string | null };
    page().onSave();
    expect(page().problem).not.toBeNull(); // no save button while saving
    page().onSave();
    expect(mockModule.addManualTrip).toHaveBeenCalledTimes(1);
  });
});
