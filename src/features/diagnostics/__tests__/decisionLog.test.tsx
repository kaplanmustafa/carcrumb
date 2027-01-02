/** "Son kararlar": entry → row mapping, page states and the hook (native module mocked). */
import type { DecisionLogCode, DecisionLogEntry } from '../../../../modules/carcrumb-detection';
import { all, flatten, texts } from '../../../__testutils__/elementTree';
import { harness } from '../../../__testutils__/hookHarness';

jest.mock('react', () => ({
  ...jest.requireActual('react'),
  ...require('../../../__testutils__/hookHarness').harness.react,
}));
jest.mock('../../../design/components', () =>
  require('../../../__testutils__/elementTree').stubComponents(['Destination', 'DetailRow', 'Section', 'Txt']),
);

const mockModule = { getDecisionLog: jest.fn(), addListener: jest.fn() };
jest.mock('../../../../modules/carcrumb-detection', () => ({
  __esModule: true,
  get default() {
    return mockModule;
  },
}));
const mockAppListeners: ((s: string) => void)[] = [];
jest.mock('react-native', () => ({
  AppState: {
    addEventListener: (_: string, fn: (s: string) => void) => {
      mockAppListeners.push(fn);
      return { remove: () => mockAppListeners.splice(mockAppListeners.indexOf(fn), 1) };
    },
  },
}));

import { DecisionLogPage, type DecisionLogState } from '../DecisionLogPage';
import { decisionRows } from '../decisionLog';
import { useDecisionLog } from '../useDecisionLog';

const NOW = new Date(2026, 11, 28, 18, 0).getTime();
const AT = new Date(2026, 11, 28, 16, 3).getTime();
const entry = (code: DecisionLogCode, value: number | null = null, limit: number | null = null): DecisionLogEntry => ({
  at: AT,
  code,
  value,
  limit,
});
const detail = (e: DecisionLogEntry) => decisionRows([e], NOW)[0].detail;

describe('decisionRows', () => {
  it('shows the measured value and the threshold in the unit of the code', () => {
    expect(decisionRows([entry('shortTripDriveTooShort', 40, 60)], NOW)[0]).toMatchObject({
      title: 'Kısa yolculuk yok: araç süresi kısa',
      detail: 'Bugün 16:03 · Ölçülen 40 sn, gereken en az 60 sn',
    });
    expect(detail(entry('driveNotConfirmed', 12.4, 18))).toContain('Ölçülen 12 km/sa, gereken en az 18 km/sa');
    expect(detail(entry('shortTripDriveTooOld', 14, 10))).toContain('Ölçülen 14 dk, izin verilen en çok 10 dk');
    expect(detail(entry('shortTripTooFewSteps', 3, 10))).toContain('Ölçülen 3, gereken en az 10');
    expect(detail(entry('shortTripTooClose', 180, 250))).toContain('Ölçülen 180 m, gereken en az 250 m');
    expect(detail(entry('parkSkippedTooFewSteps', 4, 10))).toContain('Ölçülen 4, gereken en az 10');
    expect(detail(entry('parkSkippedShortWalk', 20, 60))).toContain('Ölçülen 20 sn, gereken en az 60 sn');
    expect(detail(entry('tripsRecovered', 2))).toBe('Bugün 16:03 · Sayı: 2');
  });

  it('shows the GPS error of a saved park and how far a correction moved it, in whole metres', () => {
    for (const code of ['parkSavedHigh', 'parkSavedLow', 'parkSavedUnlinked'] as const) {
      expect(detail(entry(code, 8))).toBe('Bugün 16:03 · GPS hata payı ±8 m');
      expect(detail(entry(code))).toBe('Bugün 16:03');
    }
    expect(decisionRows([entry('parkSetManually', 14)], NOW)[0]).toMatchObject({
      title: 'Park yeri elle ayarlandı',
      detail: 'Bugün 16:03 · Otomatik yerden 14 m uzakta',
    });
    expect(detail(entry('parkSetManually', 0))).toContain('0 m');
    expect(detail(entry('parkSetManually'))).toBe('Bugün 16:03');
  });

  it('shows the height difference to the last good GPS fix with its sign and one decimal', () => {
    expect(decisionRows([entry('parkElevation', -5.8)], NOW)[0]).toMatchObject({
      title: 'Girişe göre yükseklik ölçüldü',
      detail: 'Bugün 16:03 · Fark -5,8 m',
    });
    expect(detail(entry('parkElevation', 3))).toContain('3,0 m');
    expect(detail(entry('parkElevation'))).toBe('Bugün 16:03');
  });

  it('shows only the time without numbers (also for a measured code with a missing one)', () => {
    expect(detail(entry('drivingStarted'))).toBe('Bugün 16:03');
    expect(detail(entry('shortTripTooClose', null, 250))).toBe('Bugün 16:03');
    expect(detail(entry('shortTripTooClose', 180, null))).toBe('Bugün 16:03');
  });

  it('keeps the order; keys are unique and stay the same when a newer entry arrives', () => {
    const old = [entry('drivingStarted'), entry('drivingStarted')];
    const before = decisionRows(old, NOW).map((r) => r.key);
    const after = decisionRows([entry('maybeParked'), ...old], NOW);
    expect(new Set(before).size).toBe(2);
    expect(after.slice(1).map((r) => r.key)).toEqual(before);
    expect(after[0].title).toBe('Park ihtimali: doğrulanıyor');
  });
});

describe('DecisionLogPage', () => {
  const page = (log: DecisionLogState) => flatten(DecisionLogPage({ log }));
  it('loading, empty, failed and filled', () => {
    expect(texts(page(null))).toEqual([]);
    expect(texts(page([]))).toEqual(['Henüz kayıt yok.']);
    expect(texts(page('failed'))).toEqual(['Kararlar okunamadı.']);
    expect(all(page([entry('drivingStarted'), entry('wakeVisit')]), 'DetailRow')).toHaveLength(2);
  });
});

describe('useDecisionLog', () => {
  const settle = async () => {
    for (let i = 0; i < 10; i++) await Promise.resolve();
  };
  let onState: () => void;
  const remove = jest.fn();
  beforeEach(() => {
    harness.reset();
    jest.clearAllMocks();
    mockAppListeners.length = 0;
    mockModule.addListener.mockImplementation((_: string, fn: () => void) => {
      onState = fn;
      return { remove };
    });
  });

  it('loads on mount, on state changes and on return to the foreground', async () => {
    mockModule.getDecisionLog.mockResolvedValue([entry('drivingStarted')]);
    expect(harness.render(useDecisionLog)).toBeNull();
    await settle();
    expect(harness.render(useDecisionLog)).toEqual([entry('drivingStarted')]);
    onState();
    mockAppListeners[0]('background');
    mockAppListeners[0]('active');
    expect(mockModule.getDecisionLog).toHaveBeenCalledTimes(3);
  });

  it('reports a failed read; an older answer never replaces a newer one', async () => {
    let first!: (v: DecisionLogEntry[]) => void;
    mockModule.getDecisionLog.mockReturnValueOnce(new Promise((r) => (first = r))).mockRejectedValueOnce(new Error('x'));
    harness.render(useDecisionLog);
    onState();
    await settle();
    first([entry('wakeVisit')]);
    await settle();
    expect(harness.render(useDecisionLog)).toBe('failed');
  });
});
