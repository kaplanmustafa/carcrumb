/**
 * TripScreens section logic (no renderer: design components are stubs, the element tree is
 * inspected, see src/__testutils__/elementTree.ts).
 */
import type { TripRecord } from '../../../../modules/carcrumb-detection';
import { all, flatten, texts } from '../../../__testutils__/elementTree';
import { formatDay, formatTime } from '../format';
import { HistoryPage, TripMapPage, TripPage, tripIdFromValue, tripMapIdFromValue, tripMapValue, tripValue } from '../TripScreens';

jest.mock('../../../design/components', () =>
  require('../../../__testutils__/elementTree').stubComponents([
    'DetailRow',
    'Destination',
    'EmptyState',
    'NavLabel',
    'NavRow',
    'Section',
    'Txt',
  ]),
);
jest.mock('../../../design/RouteMap', () => require('../../../__testutils__/elementTree').stubComponents(['RouteMap', 'RouteMapPage']));

const t0 = Date.UTC(2026, 10, 26, 11, 0);
const trip = (over: Partial<TripRecord> = {}): TripRecord => ({
  id: 4,
  startedAt: t0,
  endedAt: t0 + 23 * 60_000,
  status: 'confirmed',
  distanceMeters: 12_400,
  pendingParkNote: null,
  source: 'auto',
  ...over,
});
const pt = (lat: number) => ({ latitude: lat, longitude: -40.0, timestamp: 1_800_000_000_000 + Math.round((lat - 41) * 1e7) });
const at = (ms: number) => formatTime(ms);
const summary = (els: ReturnType<typeof flatten>) => all(els, 'DetailRow')[0].props;

describe('trip value routing', () => {
  it('round-trips ids and rejects anything else', () => {
    expect(tripIdFromValue(tripValue(42))).toBe(42);
    expect(tripIdFromValue('history')).toBeNull();
    expect(tripIdFromValue('trip:')).toBeNull();
    expect(tripIdFromValue('trip:-1')).toBeNull();
    expect(tripIdFromValue('trip:1x')).toBeNull();
    expect(tripMapIdFromValue(tripMapValue(42))).toBe(42);
    expect(tripMapIdFromValue(tripValue(42))).toBeNull();
    expect(tripIdFromValue(tripMapValue(42))).toBeNull();
  });
});

describe('HistoryPage', () => {
  it('loaded and empty → empty state only', () => {
    const els = flatten(HistoryPage({ trips: [], loaded: true }));
    expect(all(els, 'EmptyState')).toHaveLength(1);
    expect(all(els, 'Section')).toHaveLength(0);
  });

  it('not loaded yet → no empty state flash', () => {
    const els = flatten(HistoryPage({ trips: [], loaded: false }));
    expect(all(els, 'EmptyState')).toHaveLength(0);
  });

  it('one row per trip linking to its page; status note only for non-confirmed trips', () => {
    const trips = [trip({ id: 1 }), trip({ id: 2, status: 'uncertain' }), trip({ id: 3, status: 'open', endedAt: null })];
    const els = flatten(HistoryPage({ trips, loaded: true }));
    expect(all(els, 'NavRow').map((e) => e.props.value)).toEqual(['trip:1', 'trip:2', 'trip:3']);
    expect(all(els, 'DetailRow').map((e) => e.props.note)).toEqual([undefined, 'Belirsiz', 'Devam ediyor']);
    expect(all(els, 'Section')[0].props.footer).toBe(
      'Belirsiz yolculuklar araç bağlantısı olmadan kaydedildi; parkları “Olası park” olarak yazılır. Günlük toplama yalnızca senin aracınla yapıldığı onaylanan yolculuklar girer.',
    );
  });

  it('one section per day with its total; rows show only the times, the explanation comes last', () => {
    const day = 24 * 3_600_000;
    const trips = [trip({ id: 3 }), trip({ id: 2, startedAt: t0 - 3_600_000, endedAt: t0 - 1_800_000 }), trip({ id: 1, startedAt: t0 - day, endedAt: t0 - day + 60_000, status: 'uncertain' })];
    const els = flatten(HistoryPage({ trips, loaded: true }));
    const sections = all(els, 'Section');
    expect(sections.map((s) => s.props.title)).toEqual([formatDay(t0), formatDay(t0 - day)]);
    expect(sections.map((s) => s.props.titleDetail)).toEqual(['53 dk · 24,8 km', undefined]);
    expect(sections.map((s) => s.props.footer !== undefined)).toEqual([false, true]);
    expect(all(els, 'DetailRow')[0].props.title).toBe(`${at(t0)} → ${at(t0 + 23 * 60_000)}`);
  });

  it('no uncertain trip → no explanation; "Yolculuk ekle" is offered, also in an empty list', () => {
    expect(all(flatten(HistoryPage({ trips: [trip()], loaded: true })), 'Section')[0].props.footer).toBeUndefined();
    for (const trips of [[], [trip()]]) {
      const els = flatten(HistoryPage({ trips, loaded: true, addTripValue: 'addtrip' }));
      expect(all(els, 'NavRow')[0].props.value).toBe('addtrip');
    }
  });
});

describe('TripPage', () => {
  const page = (t: TripRecord, route: Parameters<typeof TripPage>[0]['route']) => flatten(TripPage({ trip: t, route }));

  it('loading → loading text, no map', () => {
    const els = page(trip(), { status: 'loading' });
    expect(texts(els)).toContain('Rota yükleniyor…');
    expect(all(els, 'RouteMap')).toHaveLength(0);
  });

  it('error → error text, no map, facts still shown', () => {
    const els = page(trip(), { status: 'error' });
    expect(texts(els)).toContain('Rota şu an okunamadı.');
    expect(all(els, 'RouteMap')).toHaveLength(0);
    expect(summary(els)).toMatchObject({ detail: '23 dk · 12,4 km', note: undefined });
  });

  it('ready with a route → map with the points, no fallback text', () => {
    const points = [pt(41.0), pt(41.01), pt(41.02)];
    const els = page(trip(), { status: 'ready', points });
    const maps = all(els, 'RouteMap');
    expect(maps).toHaveLength(1);
    expect(maps[0].props.points).toBe(points);
    expect(maps[0].props.camera).toBeTruthy();
    expect(texts(els)).toHaveLength(0);
    expect(all(els, 'NavRow')).toHaveLength(0);
  });

  it('the map gets the action that opens it full screen', () => {
    const onOpenMap = jest.fn();
    const els = flatten(TripPage({ trip: trip(), route: { status: 'ready', points: [pt(41.0), pt(41.01)] }, onOpenMap }));
    expect(all(els, 'RouteMap')[0].props.onOpen).toBe(onOpenMap);
  });

  it('full-screen map: the route once loaded, a text until then or on an error', () => {
    const points = [pt(41.0), pt(41.01)];
    const ready = all(flatten(TripMapPage({ trip: trip(), route: { status: 'ready', points } })), 'RouteMapPage')[0];
    expect(ready.props).toMatchObject({ value: 'trip-map:4', points });
    expect(texts(flatten(TripMapPage({ trip: trip(), route: { status: 'loading' } })))).toHaveLength(1);
    expect(texts(flatten(TripMapPage({ trip: trip(), route: { status: 'error' } })))).toHaveLength(1);
  });

  it.each([[[]], [[pt(41.0)]]])('ready with %j → "no route" text, no map (rotasız)', (points) => {
    const els = page(trip({ distanceMeters: null }), { status: 'ready', points });
    expect(texts(els)).toEqual(['Bu yolculuk için rota kaydı yok.']);
    expect(all(els, 'RouteMap')).toHaveLength(0);
  });

  it('confirmed trip: times, duration and distance in one row, no status note', () => {
    const els = page(trip(), { status: 'ready', points: [] });
    expect(all(els, 'DetailRow')).toHaveLength(1);
    expect(summary(els)).toEqual({ title: `${at(t0)} → ${at(t0 + 23 * 60_000)}`, detail: '23 dk · 12,4 km', note: undefined });
    expect(all(els, 'Section')[1].props.footer).toBeUndefined();
  });

  it('hand-added trip: "Elle eklendi" status, note and no-route text (also in the list)', () => {
    const m = trip({ source: 'manual' });
    const els = page(m, { status: 'ready', points: [] });
    expect(summary(els).note).toBe('Elle eklendi');
    expect(all(els, 'Section')[1].props.footer).toEqual(expect.stringContaining('sen ekledin'));
    expect(all(els, 'Txt').map((e) => e.props.children)).toContain('Elle eklenen yolculukların rotası olmaz.');
    expect(all(flatten(HistoryPage({ trips: [m], loaded: true })), 'DetailRow')[0].props.note).toBe('Elle eklendi');
  });

  it('uncertain trip: "Belirsiz" with the no-car-link note (its park is still saved as "Olası park")', () => {
    const els = page(trip({ status: 'uncertain' }), { status: 'ready', points: [] });
    expect(summary(els).note).toBe('Belirsiz');
    expect(all(els, 'Section')[1].props.footer).toBe('Araç bağlantısı olmadan kaydedildi (otobüs, taksi ya da başka bir araç olabilir).');
  });

  it('open trip: the start and one "Devam ediyor"', () => {
    const els = page(trip({ status: 'open', endedAt: null, distanceMeters: null }), { status: 'loading' });
    expect(summary(els)).toEqual({ title: at(t0), detail: 'Devam ediyor', note: undefined });
  });
});
