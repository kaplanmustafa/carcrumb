import { harness } from '../../__testutils__/hookHarness';

jest.mock('react', () => require('../../__testutils__/hookHarness').harness.react);

const mockApp = { currentState: 'active', listener: undefined as ((s: string) => void) | undefined, remove: jest.fn() };
jest.mock('react-native', () => ({
  AppState: {
    get currentState() {
      return mockApp.currentState;
    },
    addEventListener: (_n: string, fn: (s: string) => void) => {
      mockApp.listener = fn;
      return { remove: mockApp.remove };
    },
  },
}));

import { useForegroundValue, useIsForeground } from '../useForegroundValue';

/** Renders until the state settles (effects set state). */
const show = (value: string) => {
  harness.render(() => useForegroundValue(value));
  harness.render(() => useForegroundValue(value));
  return harness.render(() => useForegroundValue(value));
};

beforeEach(() => {
  harness.reset();
  mockApp.remove.mockClear();
});

it('launched in the background: nothing until the app comes to the front', () => {
  mockApp.currentState = 'background';
  expect(show('park 1')).toBeNull();
  expect(show('park 2')).toBeNull();
  mockApp.listener!('active');
  expect(show('park 2')).toBe('park 2');
});

it('a park recorded in the background is not shown before the app is opened', () => {
  mockApp.currentState = 'active';
  expect(show('park 1')).toBe('park 1');
  mockApp.listener!('inactive');
  expect(show('park 1')).toBe('park 1');
  mockApp.listener!('background');
  expect(show('park 2')).toBe('park 1');
  mockApp.listener!('active');
  expect(show('park 2')).toBe('park 2');
});

it('coming to the front before the listener is attached is not missed', () => {
  let reads = 0;
  Object.defineProperty(mockApp, 'currentState', { configurable: true, get: () => (reads++ < 2 ? 'background' : 'active') });
  expect(show('park 1')).toBe('park 1');
  Object.defineProperty(mockApp, 'currentState', { configurable: true, writable: true, value: 'active' });
});

it('unmount removes the listener', () => {
  show('park 1');
  harness.unmount();
  expect(mockApp.remove).toHaveBeenCalledTimes(1);
});

it('useIsForeground: false only in the background (the full-screen park map is removed then)', () => {
  mockApp.currentState = 'active';
  const foreground = () => harness.render(() => useIsForeground());
  expect(foreground()).toBe(true);
  mockApp.listener!('inactive');
  expect(foreground()).toBe(true);
  mockApp.listener!('background');
  expect(foreground()).toBe(false);
  mockApp.listener!('active');
  expect(foreground()).toBe(true);
});
