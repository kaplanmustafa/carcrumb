/**
 * useDiagnostics (5 s polling only while mounted), shareTrace, readRecording and
 * useDiagnosticsTools (car audio probe + sensor recording switch), with the native module and
 * Share mocked and React hooks replaced by the test harness (src/__testutils__/hookHarness.ts).
 */
import type { Diagnostics } from '../../../../modules/carcrumb-detection';
import { harness } from '../../../__testutils__/hookHarness';

jest.mock('react', () => require('../../../__testutils__/hookHarness').harness.react);

const mockModule = {
  getDiagnostics: jest.fn(),
  listTraces: jest.fn(),
  getTracePath: jest.fn(),
  addListener: jest.fn(),
  getTraceRecording: jest.fn(),
  setTraceRecording: jest.fn(),
  deleteTraces: jest.fn(),
  probeCarAudio: jest.fn(),
};
jest.mock('../../../../modules/carcrumb-detection', () => ({
  __esModule: true,
  get default() {
    return mockModule;
  },
}));
const mockShare = { share: jest.fn() };
const mockAppStateListeners: ((s: string) => void)[] = [];
jest.mock('react-native', () => ({
  get Share() {
    return mockShare;
  },
  AppState: {
    currentState: 'active',
    addEventListener: (_: string, fn: (s: string) => void) => {
      mockAppStateListeners.push(fn);
      return { remove: () => mockAppStateListeners.splice(mockAppStateListeners.indexOf(fn), 1) };
    },
  },
}));

import { readRecording, shareTrace, useDiagnostics, useDiagnosticsTools } from '../useDiagnostics';

/** Promise callbacks only (fake timers are on: no setTimeout-based flush). */
const settle = async () => {
  for (let i = 0; i < 10; i++) await Promise.resolve();
};

function deferred<T>() {
  let resolve!: (v: T) => void;
  const promise = new Promise<T>((r) => (resolve = r));
  return { promise, resolve };
}

const diag = (tag: string) => ({ engine: { tag } }) as unknown as Diagnostics;

let stateListener: (() => void) | undefined;
const sub = { remove: jest.fn() };

beforeEach(() => {
  jest.useFakeTimers();
  harness.reset();
  jest.clearAllMocks();
  mockModule.getDiagnostics.mockResolvedValue(diag('a'));
  mockModule.listTraces.mockReturnValue(['20261126-1.jsonl']);
  mockModule.addListener.mockImplementation((_n: string, fn: () => void) => {
    stateListener = fn;
    return sub;
  });
});

afterEach(() => {
  jest.useRealTimers();
});

describe('useDiagnostics', () => {
  it('reads diagnostics and traces on mount', async () => {
    expect(harness.render(useDiagnostics)).toMatchObject({ diagnostics: null, traces: [] });
    await settle();
    expect(harness.render(useDiagnostics)).toMatchObject({ diagnostics: diag('a'), traces: ['20261126-1.jsonl'] });
    expect(mockModule.getDiagnostics).toHaveBeenCalledTimes(1);
  });

  it('polls every 5 s only while mounted; unmount clears the interval and the listener', async () => {
    expect(jest.getTimerCount()).toBe(0);
    harness.render(useDiagnostics);
    expect(jest.getTimerCount()).toBe(1);

    jest.advanceTimersByTime(4_999);
    expect(mockModule.getDiagnostics).toHaveBeenCalledTimes(1);
    jest.advanceTimersByTime(1);
    expect(mockModule.getDiagnostics).toHaveBeenCalledTimes(2);
    jest.advanceTimersByTime(10_000);
    expect(mockModule.getDiagnostics).toHaveBeenCalledTimes(4);

    harness.unmount();
    expect(jest.getTimerCount()).toBe(0);
    expect(sub.remove).toHaveBeenCalledTimes(1);
    jest.advanceTimersByTime(60_000);
    expect(mockModule.getDiagnostics).toHaveBeenCalledTimes(4);
  });

  it('re-rendering does not start a second interval', () => {
    harness.render(useDiagnostics);
    harness.render(useDiagnostics);
    harness.render(useDiagnostics);
    expect(jest.getTimerCount()).toBe(1);
    expect(mockModule.addListener).toHaveBeenCalledTimes(1);
  });

  it('refreshes on state change and on the button', async () => {
    const { refresh } = harness.render(useDiagnostics);
    stateListener!();
    refresh();
    expect(mockModule.getDiagnostics).toHaveBeenCalledTimes(3);
  });

  it('an older read finishing last does not overwrite a newer one', async () => {
    harness.render(useDiagnostics);
    await settle();
    const older = deferred<Diagnostics>();
    mockModule.getDiagnostics.mockReturnValueOnce(older.promise);
    stateListener!(); // A, hangs
    mockModule.getDiagnostics.mockResolvedValueOnce(diag('b'));
    harness.render(useDiagnostics).refresh(); // B
    await settle();
    expect(harness.render(useDiagnostics).diagnostics).toEqual(diag('b'));
    const sets = harness.setCalls;

    older.resolve(diag('old'));
    await settle();
    expect(harness.setCalls).toBe(sets);
    expect(harness.render(useDiagnostics).diagnostics).toEqual(diag('b'));
  });

  it('engine error → diagnostics null, traces still listed', async () => {
    mockModule.getDiagnostics.mockRejectedValue(new Error('not started'));
    harness.render(useDiagnostics);
    await settle();
    expect(harness.render(useDiagnostics)).toMatchObject({ diagnostics: null, traces: ['20261126-1.jsonl'] });
  });

  it('release build: no traces', async () => {
    mockModule.listTraces.mockReturnValue([]);
    harness.render(useDiagnostics);
    await settle();
    expect(harness.render(useDiagnostics).traces).toEqual([]);
  });

  it('a read finishing after unmount sets no state', async () => {
    const pending = deferred<Diagnostics>();
    mockModule.getDiagnostics.mockReturnValue(pending.promise);
    harness.render(useDiagnostics);
    harness.unmount();
    pending.resolve(diag('late'));
    await settle();
    expect(harness.setCallsAfterUnmount).toBe(0);
    expect(mockModule.listTraces).not.toHaveBeenCalled();
  });
});

describe('shareTrace', () => {
  it('no path (release build / unknown name) → no share sheet', async () => {
    mockModule.getTracePath.mockReturnValue(null);
    await shareTrace('x.jsonl');
    expect(mockModule.getTracePath).toHaveBeenCalledWith('x.jsonl');
    expect(mockShare.share).not.toHaveBeenCalled();
  });

  it('shares the file as a file:// URL', async () => {
    mockShare.share.mockResolvedValue({ action: 'sharedAction' });
    mockModule.getTracePath.mockReturnValue('/data/traces/20261126-1.jsonl');
    await shareTrace('20261126-1.jsonl');
    expect(mockShare.share).toHaveBeenCalledWith({ url: 'file:///data/traces/20261126-1.jsonl' });
  });

  it('a cancelled / failed share sheet does not throw', async () => {
    mockShare.share.mockRejectedValue(new Error('cancelled'));
    mockModule.getTracePath.mockReturnValue('/data/traces/a.jsonl');
    await expect(shareTrace('a.jsonl')).resolves.toBeUndefined();
  });

  /**
   * The real path is under "Library/Application Support/traces" (a space). The URL is built
   * by plain concatenation, without percent-encoding; whether iOS accepts it depends on
   * React Native's NSURL conversion. Pinned here so a change is deliberate; verify on device
   * (docs/FIELD_TEST.md) that sharing works from that directory.
   */
  it('percent-encodes the path (it contains spaces)', async () => {
    mockShare.share.mockResolvedValue({ action: 'sharedAction' });
    mockModule.getTracePath.mockReturnValue('/var/mobile/Library/Application Support/traces/a.jsonl');
    await shareTrace('a.jsonl');
    expect(mockShare.share).toHaveBeenCalledWith({ url: 'file:///var/mobile/Library/Application%20Support/traces/a.jsonl' });
  });
});

describe('readRecording', () => {
  it('off → { enabled: false }', () => {
    mockModule.getTraceRecording.mockReturnValue({ enabled: false, until: null });
    expect(readRecording()).toEqual({ enabled: false });
  });

  it('on → until as a Date (ms since 1970)', () => {
    const until = Date.UTC(2026, 11, 28, 9);
    mockModule.getTraceRecording.mockReturnValue({ enabled: true, until });
    expect(readRecording()).toEqual({ enabled: true, until: new Date(until) });
  });

  it('on without an end date → until null', () => {
    mockModule.getTraceRecording.mockReturnValue({ enabled: true, until: null });
    expect(readRecording()).toEqual({ enabled: true, until: null });
  });

  it('bridge throws → null (unknown), does not throw', () => {
    mockModule.getTraceRecording.mockImplementation(() => {
      throw new Error('module missing');
    });
    expect(readRecording()).toBeNull();
  });
});

describe('useDiagnosticsTools', () => {
  const onTracesChanged = jest.fn();
  const tools = () => harness.render(() => useDiagnosticsTools(onTracesChanged));
  const probeResult = { current: ['carPlay'], ambient: ['carPlay'], inputs: ['carPlay'] };

  beforeEach(() => {
    mockModule.getTraceRecording.mockReturnValue({ enabled: false, until: null });
  });

  it('starts idle with the recording state read once', () => {
    expect(tools()).toMatchObject({ probe: 'idle', recording: { enabled: false } });
    tools();
    expect(mockModule.getTraceRecording).toHaveBeenCalledTimes(1);
  });

  it('unreadable recording state on mount → null', () => {
    mockModule.getTraceRecording.mockImplementation(() => {
      throw new Error('x');
    });
    expect(tools().recording).toBeNull();
  });

  it('probe: running, then the result', async () => {
    const pending = deferred<typeof probeResult>();
    mockModule.probeCarAudio.mockReturnValue(pending.promise);
    tools().runProbe();
    expect(tools().probe).toBe('running');
    pending.resolve(probeResult);
    await settle();
    expect(tools().probe).toEqual(probeResult);
    expect(mockModule.probeCarAudio).toHaveBeenCalledTimes(1);
  });

  it('probe rejection → failed (no throw)', async () => {
    mockModule.probeCarAudio.mockRejectedValue(new Error('session'));
    tools().runProbe();
    await settle();
    expect(tools().probe).toBe('failed');
  });

  it('probe finishing after unmount sets no state', async () => {
    const pending = deferred<typeof probeResult>();
    mockModule.probeCarAudio.mockReturnValue(pending.promise);
    tools().runProbe();
    harness.unmount();
    pending.resolve(probeResult);
    await settle();
    expect(harness.setCallsAfterUnmount).toBe(0);
  });

  it('turning recording on → setTraceRecording(true), state re-read, traces refreshed', async () => {
    mockModule.setTraceRecording.mockResolvedValue(undefined);
    tools().setRecording(true);
    expect(mockModule.setTraceRecording).toHaveBeenCalledWith(true);
    expect(onTracesChanged).not.toHaveBeenCalled();
    const until = Date.UTC(2026, 11, 28);
    mockModule.getTraceRecording.mockReturnValue({ enabled: true, until });
    await settle();
    expect(tools().recording).toEqual({ enabled: true, until: new Date(until) });
    expect(onTracesChanged).toHaveBeenCalledTimes(1);
  });

  it('turning off with a rejection (ERR_TRACE_DELETE) still re-reads and refreshes traces', async () => {
    mockModule.getTraceRecording.mockReturnValue({ enabled: true, until: Date.UTC(2026, 11, 28) });
    tools();
    mockModule.setTraceRecording.mockRejectedValue(Object.assign(new Error('delete'), { code: 'ERR_TRACE_DELETE' }));
    mockModule.getTraceRecording.mockReturnValue({ enabled: false, until: null });
    tools().setRecording(false);
    await settle();
    expect(mockModule.setTraceRecording).toHaveBeenCalledWith(false);
    expect(tools().recording).toEqual({ enabled: false });
    expect(onTracesChanged).toHaveBeenCalledTimes(1);
  });

  it('switch finishing after unmount sets no state and does not refresh', async () => {
    const pending = deferred<void>();
    mockModule.setTraceRecording.mockReturnValue(pending.promise);
    tools().setRecording(true);
    harness.unmount();
    pending.resolve();
    await settle();
    expect(harness.setCallsAfterUnmount).toBe(0);
    expect(onTracesChanged).not.toHaveBeenCalled();
  });

  describe('deleteFailed / deleteTraces / refreshRecording', () => {
    const deleteError = () => Object.assign(new Error('delete'), { code: 'ERR_TRACE_DELETE' });

    it('starts with deleteFailed false', () => {
      expect(tools().deleteFailed).toBe(false);
    });

    it('turning off rejected → deleteFailed true; a later successful switch-off resets it', async () => {
      mockModule.setTraceRecording.mockRejectedValueOnce(deleteError());
      tools().setRecording(false);
      await settle();
      expect(tools().deleteFailed).toBe(true);

      mockModule.setTraceRecording.mockResolvedValueOnce(undefined);
      tools().setRecording(false);
      await settle();
      expect(tools().deleteFailed).toBe(false);
    });

    it('turning on rejected → deleteFailed stays false, state re-read, traces refreshed', async () => {
      mockModule.setTraceRecording.mockRejectedValue(new Error('x'));
      tools().setRecording(true);
      await settle();
      expect(mockModule.setTraceRecording).toHaveBeenCalledWith(true);
      expect(tools()).toMatchObject({ deleteFailed: false, recording: { enabled: false } });
      expect(onTracesChanged).toHaveBeenCalledTimes(1);
    });

    it('deleteTraces → bridge deleteTraces(), state re-read, traces refreshed, deleteFailed false', async () => {
      const pending = deferred<void>();
      mockModule.deleteTraces.mockReturnValue(pending.promise);
      tools().deleteTraces();
      expect(mockModule.deleteTraces).toHaveBeenCalledTimes(1);
      expect(mockModule.setTraceRecording).not.toHaveBeenCalled();
      expect(onTracesChanged).not.toHaveBeenCalled();
      const reads = mockModule.getTraceRecording.mock.calls.length;
      pending.resolve();
      await settle();
      expect(mockModule.getTraceRecording.mock.calls.length).toBe(reads + 1);
      expect(onTracesChanged).toHaveBeenCalledTimes(1);
      expect(tools().deleteFailed).toBe(false);
    });

    it('deleteTraces rejected → deleteFailed true (traces still refreshed); retry success resets it', async () => {
      mockModule.deleteTraces.mockRejectedValueOnce(deleteError());
      tools().deleteTraces();
      await settle();
      expect(tools().deleteFailed).toBe(true);
      expect(onTracesChanged).toHaveBeenCalledTimes(1);

      mockModule.deleteTraces.mockResolvedValueOnce(undefined);
      tools().deleteTraces();
      await settle();
      expect(tools().deleteFailed).toBe(false);
      expect(onTracesChanged).toHaveBeenCalledTimes(2);
    });

    it('deleteTraces finishing after unmount sets no state and does not refresh', async () => {
      const pending = deferred<void>();
      mockModule.deleteTraces.mockReturnValue(pending.promise);
      tools().deleteTraces();
      harness.unmount();
      pending.resolve();
      await settle();
      expect(harness.setCallsAfterUnmount).toBe(0);
      expect(onTracesChanged).not.toHaveBeenCalled();
    });

    it('refreshRecording re-reads the switch (7-day expiry) without touching deleteFailed', async () => {
      mockModule.getTraceRecording.mockReturnValue({ enabled: true, until: Date.UTC(2026, 11, 28) });
      tools();
      mockModule.deleteTraces.mockRejectedValueOnce(deleteError());
      tools().deleteTraces();
      await settle();
      mockModule.getTraceRecording.mockReturnValue({ enabled: false, until: null });
      tools().refreshRecording();
      expect(tools()).toMatchObject({ recording: { enabled: false }, deleteFailed: true });
    });

    it('refreshRecording: bridge throws → recording null, no throw', () => {
      tools();
      mockModule.getTraceRecording.mockImplementation(() => {
        throw new Error('x');
      });
      expect(() => tools().refreshRecording()).not.toThrow();
      expect(tools().recording).toBeNull();
    });
  });
});
