/** useNow: ticks in the foreground, no timer in the background, up to date on return. */
import { harness } from '../../../__testutils__/hookHarness';

jest.mock('react', () => ({
  ...jest.requireActual('react'),
  ...require('../../../__testutils__/hookHarness').harness.react,
}));
const mockApp = { foreground: true };
jest.mock('../../../design/useForegroundValue', () => ({ useIsForeground: () => mockApp.foreground }));

import { useNow } from '../useNow';

afterEach(() => jest.useRealTimers());

it('follows the clock only while the app is open', () => {
  jest.useFakeTimers({ now: 1_000_000 });
  harness.reset();
  const read = () => {
    harness.render(useNow);
    return harness.render(useNow);
  };
  expect(read()).toBe(1_000_000);
  jest.advanceTimersByTime(60_000);
  expect(read()).toBe(1_060_000);

  mockApp.foreground = false;
  read();
  expect(jest.getTimerCount()).toBe(0);
  jest.advanceTimersByTime(3_600_000);
  expect(read()).toBe(1_060_000);

  mockApp.foreground = true;
  expect(read()).toBe(4_660_000);
});
