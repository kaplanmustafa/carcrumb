/**
 * App.tsx diagnostics wiring (PushedDiagnostics is not exported): Root is rendered with the hook
 * harness, the diagnostics page is pushed, the PushedDiagnostics element is taken from the
 * destinations and rendered on its own. useDiagnostics / useDiagnosticsTools are mocked: this
 * only checks the props handed to DiagnosticsPage and that the recording switch is re-read on
 * every diagnostics refresh. Same setup as src/features/settings/__tests__/PushedSettings.test.tsx.
 */
import type { ReactElement, ReactNode } from 'react';

import { harness } from '../../../__testutils__/hookHarness';

jest.mock('react', () => ({
  ...jest.requireActual('react'),
  ...require('../../../__testutils__/hookHarness').harness.react,
}));

jest.mock('../../../../modules/carcrumb-detection', () => ({
  __esModule: true,
  default: { getRouteRetention: jest.fn(() => 'twelveMonths') },
}));
jest.mock('react-native', () => ({
  Alert: { alert: jest.fn() },
  Linking: { openURL: jest.fn(), openSettings: jest.fn() },
  Settings: { get: jest.fn(), set: jest.fn() },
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
jest.mock('../DiagnosticsPage', () => ({ ...mockStubs(['DiagnosticsPage']), DIAGNOSTICS: 'diagnostics' }));
jest.mock('../../settings/SettingsPage', () => ({ ...mockStubs(['SettingsPage']), SETTINGS: 'settings' }));

const mockDiag = { diagnostics: null as unknown, traces: ['a.jsonl'], refresh: jest.fn() };
const mockTools = {
  probe: 'idle',
  recording: { enabled: false },
  deleteFailed: true,
  runProbe: jest.fn(),
  setRecording: jest.fn(),
  deleteTraces: jest.fn(),
  refreshRecording: jest.fn(),
};
const mockUseTools = jest.fn((_onTracesChanged: () => void) => mockTools);
jest.mock('../useDiagnostics', () => ({
  useDiagnostics: () => mockDiag,
  useDiagnosticsTools: (cb: () => void) => mockUseTools(cb),
  shareTrace: jest.fn(),
}));

const mockHome = {
  data: {
    loaded: true,
    state: 'IDLE',
    diagnostics: null,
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
jest.mock('../../trips/useTrips', () => ({
  useTrips: () => ({ trips: [], listed: [], loaded: true, refresh: jest.fn() }),
  useTripRoute: () => ({ status: 'loading' }),
}));

import App from '../../../../App';

type El = ReactElement<Record<string, unknown> & { children?: ReactNode }>;
type Nav = { path: string[]; onPathChange: (p: string[]) => void; destinations: El };

const childrenOf = (el: El): El[] => ([] as unknown[]).concat(el.props.children ?? []).flat(Infinity).filter(Boolean) as El[];

/** Pushes the diagnostics page on Root and returns the PushedDiagnostics component. */
function pushedDiagnostics(): () => El {
  const Root = (App() as El).type as () => El;
  const render = () => harness.render(Root).props.navigation as Nav;
  render().onPathChange(['diagnostics']);
  const el = childrenOf(render().destinations).find((e) => typeof e.type === 'function' && e.type.name === 'PushedDiagnostics');
  if (!el) throw new Error('PushedDiagnostics not in destinations');
  harness.reset(); // render it as its own component from here on
  return el.type as () => El;
}

beforeEach(() => {
  harness.reset();
  jest.clearAllMocks();
  mockDiag.diagnostics = null;
});

describe('PushedDiagnostics', () => {
  it('hands deleteFailed and deleteTraces to DiagnosticsPage; tools refresh the diagnostics/traces', () => {
    const Pushed = pushedDiagnostics();
    const page = harness.render(Pushed);
    expect(page.props).toMatchObject({
      traces: ['a.jsonl'],
      recording: { enabled: false },
      deleteFailed: true,
      onDeleteTraces: mockTools.deleteTraces,
      onSetRecording: mockTools.setRecording,
      onRefresh: mockDiag.refresh,
    });
    expect(mockUseTools).toHaveBeenCalledWith(mockDiag.refresh);
  });

  it('re-reads the recording switch on mount and on every diagnostics refresh, not on plain re-renders', () => {
    const Pushed = pushedDiagnostics();
    harness.render(Pushed);
    expect(mockTools.refreshRecording).toHaveBeenCalledTimes(1);
    harness.render(Pushed);
    expect(mockTools.refreshRecording).toHaveBeenCalledTimes(1);
    mockDiag.diagnostics = { engine: { tag: 'poll 1' } };
    harness.render(Pushed);
    expect(mockTools.refreshRecording).toHaveBeenCalledTimes(2);
    mockDiag.diagnostics = { engine: { tag: 'poll 2' } };
    harness.render(Pushed);
    expect(mockTools.refreshRecording).toHaveBeenCalledTimes(3);
  });
});
