/** App.tsx `request()`: the permission dialog race (answer / error / 30 s timeout). */
import type { ReactElement } from 'react';

import { harness } from '../../../__testutils__/hookHarness';

jest.mock('react', () => ({
  ...jest.requireActual('react'),
  ...require('../../../__testutils__/hookHarness').harness.react,
}));

const mockModule = { requestMotionAuthorization: jest.fn() };
jest.mock('../../../../modules/carcrumb-detection', () => ({
  __esModule: true,
  get default() {
    return mockModule;
  },
}));
jest.mock('react-native', () => ({
  Alert: { alert: jest.fn() },
  Linking: { openURL: jest.fn(), openSettings: jest.fn() },
  Settings: { get: jest.fn(), set: jest.fn() },
}));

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
jest.mock('../OnboardingScreen', () => mockStubs(['OnboardingScreen']));
jest.mock('../../preview/DesignPreview', () => ({ ...mockStubs(['DesignPreview']), requestedPreview: () => null }));
jest.mock('../../diagnostics/DiagnosticsPage', () => ({ ...mockStubs(['DiagnosticsPage']), DIAGNOSTICS: 'diagnostics' }));
jest.mock('../../diagnostics/useDiagnostics', () => ({ useDiagnostics: jest.fn(), useDiagnosticsTools: jest.fn(), shareTrace: jest.fn() }));
jest.mock('../../settings/SettingsPage', () => ({ ...mockStubs(['SettingsPage']), SETTINGS: 'settings' }));

const mockMarkAsked = jest.fn();
jest.mock('../asked', () => ({ markAsked: (d: string) => mockMarkAsked(d) }));

const mockHome = {
  data: {
    loaded: true,
    diagnostics: {
      location: { authorization: 'always', servicesEnabled: true },
      motion: { authorization: 'notDetermined', available: true },
    },
    motionAsked: false,
    alwaysAsked: false,
    notifications: null,
    notificationsAsked: false,
  },
  refresh: jest.fn(),
};
jest.mock('../../home/useNow', () => ({ useNow: () => 0 }));
jest.mock('../../home/useHomeData', () => ({ useHomeData: () => mockHome }));
jest.mock('../../trips/useTrips', () => ({
  useTrips: () => ({ trips: [], listed: [], loaded: true, refresh: jest.fn() }),
  useTripRoute: jest.fn(),
}));

import App from '../../../../App';

type El = ReactElement<{ step: string; onContinue: () => void }>;

function pressContinue() {
  const Root = (App() as ReactElement).type as () => El;
  const screen = harness.render(Root) as El;
  expect(screen.props.step).toBe('motion');
  screen.props.onContinue();
}

function expectFinishedOnce() {
  expect(mockMarkAsked.mock.calls).toEqual([['motion']]);
  expect(mockHome.refresh).toHaveBeenCalledTimes(1);
  expect(mockMarkAsked.mock.invocationCallOrder[0]).toBeLessThan(mockHome.refresh.mock.invocationCallOrder[0]);
  expect(jest.getTimerCount()).toBe(0);
}

beforeEach(() => {
  harness.reset();
  jest.clearAllMocks();
  jest.useFakeTimers();
});
afterEach(() => jest.useRealTimers());

test.each([
  ['answer', () => Promise.resolve('authorized')],
  ['error', () => Promise.reject(new Error('dialog'))],
])('%s: finishes at once, clears the timer, nothing more after 30 s', async (_name, reply) => {
  mockModule.requestMotionAuthorization.mockImplementation(reply);
  pressContinue();
  await jest.advanceTimersByTimeAsync(0);
  expectFinishedOnce();
  await jest.advanceTimersByTimeAsync(60_000);
  expectFinishedOnce();
});

test.each(['resolve', 'reject'] as const)('no answer: finishes at 30 s; a late %s changes nothing', async (late) => {
  let settle!: { resolve: (v: unknown) => void; reject: (e: Error) => void };
  mockModule.requestMotionAuthorization.mockReturnValue(
    new Promise((resolve, reject) => {
      settle = { resolve, reject };
    }),
  );
  pressContinue();
  await jest.advanceTimersByTimeAsync(29_999);
  expect(mockMarkAsked).not.toHaveBeenCalled();
  expect(mockHome.refresh).not.toHaveBeenCalled();
  await jest.advanceTimersByTimeAsync(1);
  expectFinishedOnce();
  settle[late](new Error('late'));
  await jest.advanceTimersByTimeAsync(0);
  expectFinishedOnce();
});
