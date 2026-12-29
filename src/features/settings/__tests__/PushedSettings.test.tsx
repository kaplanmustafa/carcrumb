/**
 * App.tsx settings wiring (PushedSettings is not exported): App → Root is rendered with the
 * hook harness, the settings page is pushed through the navigation prop, and the
 * PushedSettings element is taken from the destinations. Then its logic is tested on its own:
 * optimistic retention change with rollback on failure, delete status, refresh afterwards.
 * Every screen / design component is a stub; the native module is mocked.
 */
import type { ReactElement, ReactNode } from 'react';

import { harness, flush } from '../../../__testutils__/hookHarness';

jest.mock('react', () => ({
  ...jest.requireActual('react'),
  ...require('../../../__testutils__/hookHarness').harness.react,
}));

const mockSettingsSet = jest.fn();
const mockModule = {
  getRouteRetention: jest.fn(),
  setRouteRetention: jest.fn(),
  deleteAllHistory: jest.fn(),
  getTripRoute: jest.fn(),
  requestWhenInUseAuthorization: jest.fn(),
  requestMotionAuthorization: jest.fn(),
  requestAlwaysAuthorization: jest.fn(),
  listCarDevices: jest.fn(),
  removeCarDevice: jest.fn(),
  answerCarDevice: jest.fn(),
  getNotificationAuthorization: jest.fn(),
  requestNotificationAuthorization: jest.fn(),
  getParkNotificationsEnabled: jest.fn(),
  setParkNotificationsEnabled: jest.fn(),
};
jest.mock('../../../../modules/carcrumb-detection', () => ({
  __esModule: true,
  get default() {
    return mockModule;
  },
}));
jest.mock('react-native', () => ({
  Alert: { alert: jest.fn() },
  Linking: { openURL: jest.fn(), openSettings: jest.fn() },
  Settings: { get: jest.fn(), set: (...args: unknown[]) => mockSettingsSet(...args) },
}));

// Function declaration: hoisted, so the (hoisted) jest.mock factories can call it.
function mockStubs(names: string[]) {
  return require('../../../__testutils__/elementTree').stubComponents(names);
}
jest.mock('../../../design/components', () =>
  mockStubs(['Screen', 'Destination', 'Section', 'Txt', 'InfoRow', 'DetailRow', 'NavRow', 'EmptyState', 'ChoiceRow', 'DestructiveButton']),
);
jest.mock('../../../design/RouteMap', () => mockStubs(['RouteMap']));
jest.mock('../../home/HomeScreen', () => mockStubs(['HomeScreen']));
jest.mock('../../permissions/OnboardingScreen', () => mockStubs(['OnboardingScreen']));
jest.mock('../../preview/DesignPreview', () => ({ ...mockStubs(['DesignPreview']), requestedPreview: () => null }));
jest.mock('../../diagnostics/DiagnosticsPage', () => ({ ...mockStubs(['DiagnosticsPage']), DIAGNOSTICS: 'diagnostics' }));
jest.mock('../../diagnostics/useDiagnostics', () => ({ useDiagnostics: jest.fn(), shareTrace: jest.fn() }));
jest.mock('../SettingsPage', () => ({ ...mockStubs(['SettingsPage']), SETTINGS: 'settings' }));

const mockHome = {
  data: {
    loaded: true,
    state: 'IDLE',
    diagnostics: null as unknown, // engine not running → home screen, no onboarding
    parking: null,
    recentParkings: [],
    trips: [],
    carSuggestion: null as unknown,
    storeUnavailable: false,
    motionAsked: true,
    alwaysAsked: true,
    notifications: 'authorized' as string | null,
    notificationsAsked: false,
  },
  refresh: jest.fn(),
};
jest.mock('../../home/useNow', () => ({ useNow: () => 0 }));
jest.mock('../../home/useHomeData', () => ({ useHomeData: () => mockHome }));

const mockHistory = { trips: [] as { id: number }[], listed: [] as { id: number }[], loaded: true, refresh: jest.fn() };
jest.mock('../../trips/useTrips', () => ({ useTrips: () => mockHistory, useTripRoute: () => ({ status: 'loading' }) }));

import App from '../../../../App';

type El = ReactElement<Record<string, unknown> & { children?: ReactNode }>;
type Nav = { path: string[]; onPathChange: (p: string[]) => void; destinations: El };

function deferred<T = void>() {
  let resolve!: (v: T) => void;
  let reject!: (e: unknown) => void;
  const promise = new Promise<T>((res, rej) => {
    resolve = res;
    reject = rej;
  });
  return { promise, resolve, reject };
}

const childrenOf = (el: El): El[] => ([] as unknown[]).concat(el.props.children ?? []).flat(Infinity).filter(Boolean) as El[];

/** Renders Root (with the harness), pushes `path`, returns the home element's navigation. */
function renderRoot(path: string[]): { nav: Nav; render: () => Nav } {
  const Root = (App() as El).type as () => El;
  const render = () => (harness.render(Root).props.navigation as Nav);
  render().onPathChange(path);
  return { nav: render(), render };
}

function pushedSettings(): { type: (p: { onHistoryDeleted: () => void }) => El; onHistoryDeleted: () => void } {
  const { nav } = renderRoot(['settings']);
  const el = childrenOf(nav.destinations).find((e) => typeof e.props.onHistoryDeleted === 'function');
  if (!el) throw new Error('PushedSettings not in destinations');
  return { type: el.type as never, onHistoryDeleted: el.props.onHistoryDeleted as () => void };
}

beforeEach(() => {
  harness.reset();
  jest.clearAllMocks();
  mockHistory.trips = [];
  mockModule.getRouteRetention.mockReturnValue('twelveMonths');
  mockModule.listCarDevices.mockResolvedValue([]);
  mockHome.data.carSuggestion = null;
  mockHome.data.diagnostics = null;
  mockHome.data.notifications = 'authorized';
  mockHome.data.notificationsAsked = false;
  mockModule.getParkNotificationsEnabled.mockReturnValue(true);
  mockModule.getNotificationAuthorization.mockResolvedValue('authorized');
});

describe('Root navigation', () => {
  it('settings page is mounted only while pushed', () => {
    const { nav } = renderRoot([]);
    expect(childrenOf(nav.destinations).some((e) => 'onHistoryDeleted' in e.props)).toBe(false);
    harness.reset();
    pushedSettings(); // throws if missing
  });

  it('history deleted → home data and trip history are refreshed', () => {
    const { onHistoryDeleted } = pushedSettings();
    onHistoryDeleted();
    expect(mockHome.refresh).toHaveBeenCalledTimes(1);
    expect(mockHistory.refresh).toHaveBeenCalledTimes(1);
  });

  it('trip pages of deleted trips are dropped from the navigation path', () => {
    mockHistory.trips = [{ id: 5 }];
    const { render } = renderRoot(['settings', 'trip:5']);
    expect(render().path).toEqual(['settings', 'trip:5']);
    mockHistory.trips = []; // history deleted and reloaded
    render(); // prunes during render
    expect(render().path).toEqual(['settings']);
  });
});

describe('PushedSettings: privacy policy', () => {
  it('opens the policy in the browser only on tap; a failure is swallowed', async () => {
    const { Linking } = jest.requireMock('react-native') as { Linking: { openURL: jest.Mock } };
    const { type } = pushedSettings();
    harness.reset();
    Linking.openURL.mockClear();
    const props = harness.render(() => type({ onHistoryDeleted: jest.fn() })).props as { onOpenPrivacyPolicy: () => void };
    expect(Linking.openURL).not.toHaveBeenCalled();
    Linking.openURL.mockRejectedValueOnce(new Error('no browser'));
    props.onOpenPrivacyPolicy();
    expect(Linking.openURL).toHaveBeenCalledWith('https://kaplanmustafa.github.io/carcrumb/privacy/');
    await Promise.resolve();
  });
});

describe('PushedSettings', () => {
  function mount() {
    const { type, onHistoryDeleted } = pushedSettings();
    harness.reset();
    const onDeleted = jest.fn();
    mockHome.refresh.mockClear();
    const render = () => harness.render(() => type({ onHistoryDeleted: onDeleted })).props as {
      retention: string | null;
      onRetentionChange: (v: string) => void;
      deleteStatus: string;
      onDeleteHistory: () => void;
      carDevices: { uid: string; name: string; decidedAt: number; isCar: boolean }[] | null | 'failed';
      onRemoveCarDevice: (uid: string) => void;
      parkNotifications: boolean;
      notificationAuth: string | null;
      onParkNotificationsChange: (on: boolean) => void;
      onOpenPrivacyPolicy: () => void;
    };
    return { render, onDeleted, rootOnHistoryDeleted: onHistoryDeleted };
  }

  it('shows the retention the engine has', () => {
    mockModule.getRouteRetention.mockReturnValue('forever');
    expect(mount().render()).toMatchObject({ retention: 'forever', deleteStatus: 'idle' });
  });

  it('retention change: shown at once, sent to the engine, kept on success', async () => {
    const { render } = mount();
    mockModule.setRouteRetention.mockResolvedValue(undefined);
    render().onRetentionChange('threeMonths');
    expect(render().retention).toBe('threeMonths');
    expect(mockModule.setRouteRetention).toHaveBeenCalledWith('threeMonths');
    await flush();
    expect(render().retention).toBe('threeMonths');
  });

  it('retention change failure: rolls back to what the engine actually kept', async () => {
    const { render } = mount();
    mockModule.setRouteRetention.mockRejectedValue(new Error('engine'));
    mockModule.getRouteRetention.mockReturnValue('twelveMonths');
    render().onRetentionChange('threeMonths');
    expect(render().retention).toBe('threeMonths');
    await flush();
    expect(render().retention).toBe('twelveMonths');
  });

  it('two quick changes, the first fails late: the value comes from the engine, not the stale choice', async () => {
    const { render } = mount();
    const first = deferred();
    mockModule.setRouteRetention.mockReturnValueOnce(first.promise).mockResolvedValueOnce(undefined);
    render().onRetentionChange('threeMonths');
    render().onRetentionChange('forever');
    await flush();
    mockModule.getRouteRetention.mockReturnValue('forever'); // the engine stored the last one
    first.reject(new Error('engine'));
    await flush();
    expect(render().retention).toBe('forever');
  });

  it('delete success: deleting → done, then refresh', async () => {
    const { render, onDeleted } = mount();
    const del = deferred();
    mockModule.deleteAllHistory.mockReturnValue(del.promise);
    render().onDeleteHistory();
    expect(render().deleteStatus).toBe('deleting');
    expect(onDeleted).not.toHaveBeenCalled();
    del.resolve();
    await flush();
    expect(render().deleteStatus).toBe('done');
    expect(onDeleted).toHaveBeenCalledTimes(1);
  });

  it('delete failure: deleting → failed, and still refreshes (partial deletion is visible)', async () => {
    const { render, onDeleted } = mount();
    mockModule.deleteAllHistory.mockRejectedValue({ code: 'ERR_DELETE_HISTORY', message: 'database' });
    render().onDeleteHistory();
    expect(render().deleteStatus).toBe('deleting');
    await flush();
    expect(render().deleteStatus).toBe('failed');
    expect(onDeleted).toHaveBeenCalledTimes(1);
  });

  it('a retry after a failure goes through deleting again', async () => {
    const { render } = mount();
    mockModule.deleteAllHistory.mockRejectedValueOnce(new Error('locked')).mockResolvedValueOnce(undefined);
    render().onDeleteHistory();
    await flush();
    expect(render().deleteStatus).toBe('failed');
    render().onDeleteHistory();
    expect(render().deleteStatus).toBe('deleting');
    await flush();
    expect(render().deleteStatus).toBe('done');
    expect(mockModule.deleteAllHistory).toHaveBeenCalledTimes(2);
  });

  describe('park notifications (DECISIONS "Park bildirimi")', () => {
    it('shows the stored setting', () => {
      mockModule.getParkNotificationsEnabled.mockReturnValue(false);
      expect(mount().render().parkNotifications).toBe(false);
    });

    it.each(['denied', 'authorized', 'provisional', 'notDetermined'])('null until read, then %s; read once on mount', async (status) => {
      mockModule.getNotificationAuthorization.mockResolvedValue(status);
      const { render } = mount();
      expect(render().notificationAuth).toBeNull();
      await flush();
      expect(render().notificationAuth).toBe(status);
      expect(mockModule.getNotificationAuthorization).toHaveBeenCalledTimes(1);
    });

    it('a failed permission read stays null (neutral footer), no unhandled rejection', async () => {
      mockModule.getNotificationAuthorization.mockRejectedValue(new Error('center'));
      const { render } = mount();
      render();
      await flush();
      expect(render().notificationAuth).toBeNull();
    });

    it('turning on while never asked: marks asked, shows the system dialog, takes its answer', async () => {
      mockModule.getParkNotificationsEnabled.mockReturnValue(false);
      mockModule.getNotificationAuthorization.mockResolvedValue('notDetermined');
      mockModule.requestNotificationAuthorization.mockResolvedValue('authorized');
      const { render } = mount();
      render();
      await flush();
      render().onParkNotificationsChange(true);
      expect(mockModule.setParkNotificationsEnabled).toHaveBeenCalledWith(true);
      expect(mockModule.requestNotificationAuthorization).toHaveBeenCalledTimes(1);
      expect(mockSettingsSet).toHaveBeenCalledWith({ 'carcrumb.permissionAsked.notifications': true });
      await flush();
      expect(render().notificationAuth).toBe('authorized');
    });

    it('a failed request keeps the old status, no unhandled rejection', async () => {
      mockModule.getNotificationAuthorization.mockResolvedValue('notDetermined');
      mockModule.requestNotificationAuthorization.mockRejectedValue(new Error('center'));
      const { render } = mount();
      render();
      await flush();
      render().onParkNotificationsChange(true);
      await flush();
      expect(render().notificationAuth).toBe('notDetermined');
    });

    it.each(['authorized', 'provisional', 'denied'])('turning on with %s does not ask', async (status) => {
      mockModule.getNotificationAuthorization.mockResolvedValue(status);
      const { render } = mount();
      render();
      await flush();
      render().onParkNotificationsChange(true);
      expect(mockModule.requestNotificationAuthorization).not.toHaveBeenCalled();
      expect(mockSettingsSet).not.toHaveBeenCalled();
    });

    it('turning off while never asked does not ask; on before the status is read does not ask', async () => {
      mockModule.getNotificationAuthorization.mockResolvedValue('notDetermined');
      const { render } = mount();
      render().onParkNotificationsChange(true); // status still null (not read yet)
      expect(mockModule.requestNotificationAuthorization).not.toHaveBeenCalled();
      await flush();
      render().onParkNotificationsChange(false);
      expect(mockModule.requestNotificationAuthorization).not.toHaveBeenCalled();
      expect(mockSettingsSet).not.toHaveBeenCalled();
    });

    it('switch change: shown at once and stored in the engine', () => {
      const { render } = mount();
      render().onParkNotificationsChange(false);
      expect(render().parkNotifications).toBe(false);
      expect(mockModule.setParkNotificationsEnabled).toHaveBeenCalledWith(false);
      render().onParkNotificationsChange(true);
      expect(render().parkNotifications).toBe(true);
      expect(mockModule.setParkNotificationsEnabled).toHaveBeenLastCalledWith(true);
    });
  });

  describe('car devices (DECISIONS "Araç Bluetooth\'u")', () => {
    const a = { uid: 'uid-a', name: 'Adaptör A', decidedAt: 2, isCar: true };
    const b = { uid: 'uid-b', name: 'Kulaklık B', decidedAt: 1, isCar: false };

    it('null (loading) until listCarDevices resolves, then the list', async () => {
      mockModule.listCarDevices.mockResolvedValue([a, b]);
      const { render } = mount();
      render(); // mount: effects run on the first render
      expect(render().carDevices).toBeNull();
      expect(mockModule.listCarDevices).toHaveBeenCalledTimes(1);
      await flush();
      expect(render().carDevices).toEqual([a, b]);
      expect(mockModule.listCarDevices).toHaveBeenCalledTimes(1); // read once on mount, not per render
    });

    it('a failed read shows the empty list instead of loading forever', async () => {
      mockModule.listCarDevices.mockRejectedValue({ code: 'ERR_STORE_UNAVAILABLE' });
      const { render } = mount();
      render(); // mount: effects run on the first render
      await flush();
      expect(render().carDevices).toBe('failed');
    });

    it('remove: gone at once, removeCarDevice(uid), then the list is reloaded from the engine', async () => {
      mockModule.listCarDevices.mockResolvedValue([a, b]);
      const { render } = mount();
      render(); // mount: effects run on the first render
      await flush();
      const removal = deferred();
      mockModule.removeCarDevice.mockReturnValue(removal.promise);
      mockModule.listCarDevices.mockClear().mockResolvedValue([a]);
      render().onRemoveCarDevice('uid-b');
      expect(render().carDevices).toEqual([a]);
      expect(mockModule.removeCarDevice).toHaveBeenCalledWith('uid-b');
      expect(mockModule.listCarDevices).not.toHaveBeenCalled(); // reload only after the removal
      removal.resolve();
      await flush();
      expect(mockModule.listCarDevices).toHaveBeenCalledTimes(1);
      expect(render().carDevices).toEqual([a]);
    });

    it('remove failure: the list is reloaded and shows what the engine still has', async () => {
      mockModule.listCarDevices.mockResolvedValue([a, b]);
      const { render } = mount();
      render(); // mount: effects run on the first render
      await flush();
      mockModule.removeCarDevice.mockRejectedValue({ code: 'ERR_STORE', message: 'database' });
      render().onRemoveCarDevice('uid-b');
      expect(render().carDevices).toEqual([a]); // optimistic
      await flush();
      expect(mockModule.listCarDevices).toHaveBeenCalledTimes(2);
      expect(render().carDevices).toEqual([a, b]);
    });
  });
});

describe('Root: "Bu senin araban mı?" answer', () => {
  type Actions = { onAnswerCar?: (uid: string, isCar: boolean) => void };
  const homeOf = () => {
    const Root = (App() as El).type as () => El;
    return harness.render(Root);
  };

  it.each([true, false])('answer %s → answerCarDevice, then home and history refresh; the card source is gone', async (isCar) => {
    mockHome.data.carSuggestion = { uid: 'uid-1', name: 'Adaptör', trips: 2 };
    mockModule.answerCarDevice.mockResolvedValue(undefined);
    mockHome.refresh.mockImplementation(() => {
      mockHome.data.carSuggestion = null; // the engine no longer suggests it
      return Promise.resolve();
    });
    const home = homeOf();
    expect((home.props.data as { carSuggestion: unknown }).carSuggestion).not.toBeNull();
    (home.props.actions as Actions).onAnswerCar!('uid-1', isCar);
    expect(mockModule.answerCarDevice).toHaveBeenCalledWith('uid-1', isCar);
    expect(mockHome.refresh).not.toHaveBeenCalled(); // only after the answer is stored
    await flush();
    expect(mockHome.refresh).toHaveBeenCalledTimes(1);
    expect(mockHistory.refresh).toHaveBeenCalledTimes(1);
    expect((homeOf().props.data as { carSuggestion: unknown }).carSuggestion).toBeNull();
  });

  it('answer rejected → still refreshes, no unhandled rejection', async () => {
    mockModule.answerCarDevice.mockRejectedValue({ code: 'ERR_UNKNOWN_DEVICE' });
    const home = homeOf();
    expect(() => (home.props.actions as Actions).onAnswerCar!('uid-1', true)).not.toThrow();
    await flush();
    expect(mockHome.refresh).toHaveBeenCalledTimes(1);
    expect(mockHistory.refresh).toHaveBeenCalledTimes(1);
  });
});

describe('Root: notifications onboarding step (DECISIONS "Park bildirimi")', () => {
  const diag = (authorization: string) => ({
    location: { authorization, servicesEnabled: true },
    motion: { authorization: 'authorized', available: true },
  });
  const rootEl = () => {
    const Root = (App() as El).type as () => El;
    return harness.render(Root);
  };

  it('location always + notDetermined → notifications screen; Devam asks iOS, then refreshes', async () => {
    mockHome.data.diagnostics = diag('always');
    mockHome.data.notifications = 'notDetermined';
    mockModule.requestNotificationAuthorization.mockResolvedValue('authorized');
    const el = rootEl();
    expect(el.props.step).toBe('notifications');
    (el.props.onContinue as () => void)();
    expect(mockModule.requestNotificationAuthorization).toHaveBeenCalledTimes(1);
    expect(mockModule.requestWhenInUseAuthorization).not.toHaveBeenCalled();
    await flush();
    expect(mockSettingsSet).toHaveBeenCalledWith({ 'carcrumb.permissionAsked.notifications': true });
    expect(mockHome.refresh).toHaveBeenCalledTimes(1);
  });

  it('a failed request still refreshes (no unhandled rejection)', async () => {
    mockHome.data.diagnostics = diag('always');
    mockHome.data.notifications = 'notDetermined';
    mockModule.requestNotificationAuthorization.mockRejectedValue(new Error('center'));
    (rootEl().props.onContinue as () => void)();
    await flush();
    expect(mockSettingsSet).toHaveBeenCalledWith({ 'carcrumb.permissionAsked.notifications': true });
    expect(mockHome.refresh).toHaveBeenCalledTimes(1);
  });

  it('marked as asked (request failed earlier) → home screen, the step does not come back', () => {
    mockHome.data.diagnostics = diag('always');
    mockHome.data.notifications = 'notDetermined';
    mockHome.data.notificationsAsked = true;
    const el = rootEl();
    expect(el.props.step).toBeUndefined();
    expect(el.props.navigation).toBeDefined();
  });

  it.each([
    ['always', 'authorized'],
    ['always', 'denied'],
    ['always', null],
    ['denied', 'notDetermined'],
  ])('location %s + notifications %s → home screen', (location, notifications) => {
    mockHome.data.diagnostics = diag(location);
    mockHome.data.notifications = notifications;
    const el = rootEl();
    expect(el.props.step).toBeUndefined();
    expect(el.props.navigation).toBeDefined();
  });
});

describe('directions app: settings choice → "Aracıma git"', () => {
  const { Linking, Settings } = jest.requireMock('react-native') as {
    Linking: { openURL: jest.Mock };
    Settings: { get: jest.Mock };
  };
  const park = { latitude: 41.000123, longitude: -40.000456 };
  const APPLE = 'maps://?daddr=41.000123,-40.000456&dirflg=w';
  const GOOGLE = 'https://www.google.com/maps/dir/?api=1&destination=41.000123%2C-40.000456&travelmode=walking';
  let store: Record<string, unknown>;

  beforeEach(() => {
    store = {};
    Settings.get.mockImplementation((k: string) => store[k]);
    mockSettingsSet.mockImplementation((v: Record<string, unknown>) => Object.assign(store, v));
    Linking.openURL.mockResolvedValue(undefined);
  });
  afterEach(() => {
    Settings.get.mockReset();
    mockSettingsSet.mockReset();
    Linking.openURL.mockReset();
  });

  /** The home button's handler and the settings page, sharing one preference store. */
  function mountBoth() {
    const Root = (App() as El).type as () => El;
    const { onDirections } = harness.render(Root).props.actions as { onDirections: (p: typeof park) => void };
    const { type } = pushedSettings();
    harness.reset();
    const settings = () =>
      harness.render(() => type({ onHistoryDeleted: jest.fn() })).props as {
        directionsApp: string;
        onDirectionsAppChange: (app: string) => void;
      };
    return { onDirections, settings };
  }

  it('Apple Maps by default; opened only on tap', () => {
    const { onDirections, settings } = mountBoth();
    expect(settings().directionsApp).toBe('apple');
    expect(Linking.openURL).not.toHaveBeenCalled();
    onDirections(park);
    expect(Linking.openURL.mock.calls).toEqual([[APPLE]]);
  });

  it('a choice shows at once, is stored, and the already rendered button uses it; and back', () => {
    const { onDirections, settings } = mountBoth();
    settings().onDirectionsAppChange('google');
    expect(settings().directionsApp).toBe('google');
    expect(store).toEqual({ 'carcrumb.directionsApp': 'google' });
    expect(Linking.openURL).not.toHaveBeenCalled(); // choosing sends nothing
    onDirections(park);
    settings().onDirectionsAppChange('apple');
    onDirections(park);
    expect(Linking.openURL.mock.calls).toEqual([[GOOGLE], [APPLE]]);
  });

  it('an unusable coordinate opens nothing; a failed open is swallowed', async () => {
    store['carcrumb.directionsApp'] = 'google';
    const { onDirections } = mountBoth();
    onDirections({ latitude: Number.NaN, longitude: 0 });
    expect(Linking.openURL).not.toHaveBeenCalled();
    Linking.openURL.mockRejectedValueOnce(new Error('cannot open'));
    onDirections(park);
    await flush();
    expect(Linking.openURL).toHaveBeenCalledTimes(1);
  });
});
