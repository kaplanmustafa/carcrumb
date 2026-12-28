/**
 * EditScreens section logic (no renderer: design components are stubs, the element tree is
 * inspected, see src/__testutils__/elementTree.ts).
 */
import type { ParkingRecord, RoutePoint, TripRecord } from '../../../../modules/carcrumb-detection';
import { all, flatten, texts, type El } from '../../../__testutils__/elementTree';
import {
  AddTripPage,
  FixParkPage,
  SplitPage,
  TripEditSection,
  TripQuestionSection,
  fixParkTripFromValue,
  fixParkValue,
  isFixParkValue,
  splitIdFromValue,
  splitValue,
  type TripEditActions,
} from '../EditScreens';
import { TripPage } from '../TripScreens';

jest.mock('../../../design/components', () =>
  require('../../../__testutils__/elementTree').stubComponents([
    'DateTimeRow',
    'DetailRow',
    'Destination',
    'DestructiveButton',
    'Disclosure',
    'EmptyState',
    'InfoRow',
    'NavLabel',
    'NavRow',
    'NumberField',
    'PrimaryButton',
    'RangeRow',
    'Section',
    'Txt',
  ]),
);
jest.mock('../../../design/RouteMap', () => require('../../../__testutils__/elementTree').stubComponents(['RouteMap', 'PickPointMap']));

const t0 = Date.UTC(2026, 10, 28, 9, 0);
const trip = (over: Partial<TripRecord> = {}): TripRecord => ({
  id: 4,
  startedAt: t0,
  endedAt: t0 + 10 * 60_000,
  status: 'confirmed',
  distanceMeters: 500,
  source: 'auto',
  ...over,
});
/** `count` points ~111 m apart going north, 60 s apart. */
const route = (count: number): RoutePoint[] =>
  Array.from({ length: count }, (_, i) => ({ latitude: 41.0 + i * 0.001, longitude: -40.0, accuracy: 5, timestamp: t0 + i * 60_000 }));

const makeActions = (): TripEditActions => ({ onSetConfirmed: jest.fn(), onDelete: jest.fn(), onMergeWithNext: jest.fn() });
const press = (el: El) => (el.props.onPress ?? el.props.onConfirm) as () => void;
const labels = (els: El[]) =>
  [...all(els, 'PrimaryButton'), ...all(els, 'DestructiveButton')].map((e) => e.props.label as string).sort();

describe('split route values', () => {
  it('round-trip and reject other values', () => {
    expect(splitIdFromValue(splitValue(12))).toBe(12);
    expect(splitIdFromValue('trip:12')).toBeNull();
    expect(splitIdFromValue('split:')).toBeNull();
  });
});

describe('TripEditSection', () => {
  const section = (t: TripRecord, next: TripRecord | null, canSplit: boolean, actions = makeActions()) => ({
    // As on the trip page: the question first, the folded corrections last.
    els: flatten([TripQuestionSection({ trip: t, actions }), TripEditSection({ trip: t, next, canSplit, actions })]),
    actions,
  });

  it('open trip: nothing', () => {
    expect(section(trip({ status: 'open', endedAt: null }), trip({ id: 5 }), true).els).toEqual([]);
  });

  it('uncertain trip: "Bu benim aracımdı" confirms, no "Benim aracım değildi"', () => {
    const { els, actions } = section(trip({ status: 'uncertain' }), null, false);
    expect(labels(els)).toEqual(['Bu benim aracımdı', 'Yolculuğu sil']);
    press(all(els, 'PrimaryButton')[0])();
    expect(actions.onSetConfirmed).toHaveBeenCalledWith(expect.objectContaining({ id: 4 }), true);
  });

  it('uncertain trip with an "Olası park": "Benim aracım değildi" removes it behind a confirmation', () => {
    const actions = makeActions();
    const els = flatten(TripQuestionSection({ trip: trip({ status: 'uncertain' }), actions, hasUnlinkedPark: true }));
    expect(labels(els)).toEqual(['Benim aracım değildi', 'Bu benim aracımdı']);
    const remove = all(els, 'DestructiveButton').find((b) => b.props.label === 'Benim aracım değildi')!;
    expect(remove.props.confirmMessage).toEqual(expect.stringContaining('olası park yeri silinir'));
    press(remove)();
    expect(actions.onSetConfirmed).toHaveBeenCalledWith(expect.objectContaining({ id: 4 }), false);
  });

  it('TripPage passes hasUnlinkedPark through', () => {
    const els = flatten(
      TripPage({
        trip: trip({ status: 'uncertain' }),
        route: { status: 'loading' },
        edit: { next: null, actions: makeActions(), hasUnlinkedPark: true },
      }),
    );
    expect(labels(els)).toContain('Benim aracım değildi');
  });

  it('confirmed trip: "Benim aracım değildi" behind a confirmation, unconfirms', () => {
    const { els, actions } = section(trip(), null, false);
    expect(labels(els)).toEqual(['Benim aracım değildi', 'Yolculuğu sil']);
    const unconfirm = all(els, 'DestructiveButton').find((b) => b.props.label === 'Benim aracım değildi')!;
    expect(unconfirm.props.confirmMessage).toEqual(expect.stringContaining('park yeri silinir'));
    press(unconfirm)();
    expect(actions.onSetConfirmed).toHaveBeenCalledWith(expect.objectContaining({ id: 4 }), false);
  });

  it('recovered trip: can be confirmed, marked as not mine or deleted; never split', () => {
    const { els, actions } = section(trip({ status: 'recovered', distanceMeters: null }), null, false);
    expect([...labels(els)].sort()).toEqual(['Benim aracım değildi', 'Bu benim aracımdı', 'Yolculuğu sil']);
    const confirm = all(els, 'PrimaryButton').find((b) => b.props.label === 'Bu benim aracımdı')!;
    (confirm.props.onPress as () => void)();
    expect(actions.onSetConfirmed).toHaveBeenLastCalledWith(expect.objectContaining({ id: 4 }), true);
    const deny = all(els, 'DestructiveButton').find((b) => b.props.label === 'Benim aracım değildi')!;
    expect(deny.props.confirmMessage).toEqual(expect.stringContaining('istatistiklere girmez'));
    press(deny)();
    expect(actions.onSetConfirmed).toHaveBeenLastCalledWith(expect.objectContaining({ id: 4 }), false);
  });

  it('the question is asked only for uncertain and recovered trips; corrections are folded', () => {
    const asked = (t: TripRecord) => TripQuestionSection({ trip: t, actions: makeActions() }) !== null;
    expect([trip({ status: 'uncertain' }), trip({ status: 'recovered' }), trip(), trip({ source: 'manual' }), trip({ status: 'open', endedAt: null })].map(asked)).toEqual([true, true, false, false, false]);
    expect(all(section(trip(), null, false).els, 'Disclosure')[0].props.label).toBe('Düzenle');
  });

  it('no next trip: no merge; with next: merge with that trip', () => {
    expect(labels(section(trip(), null, false).els)).not.toContain('Sonraki yolculukla birleştir');
    const next = trip({ id: 9, startedAt: t0 + 3_600_000, endedAt: t0 + 4_000_000 });
    const { els, actions } = section(trip(), next, false);
    const merge = all(els, 'DestructiveButton').find((b) => b.props.label === 'Sonraki yolculukla birleştir')!;
    expect(merge.props.confirmMessage).toEqual(expect.stringContaining('Aradaki park yeri silinir'));
    press(merge)();
    expect(actions.onMergeWithNext).toHaveBeenCalledWith(expect.objectContaining({ id: 4 }), next);
  });

  it('split row only when the route can be split, linking to the split page', () => {
    expect(all(section(trip(), null, false).els, 'NavRow')).toHaveLength(0);
    const rows = all(section(trip(), null, true).els, 'NavRow');
    expect(rows.map((r) => r.props.value)).toEqual(['split:4']);
  });

  it('delete is always offered for a closed trip, behind a confirmation', () => {
    const { els, actions } = section(trip({ status: 'recovered' }), null, false);
    const del = all(els, 'DestructiveButton').find((b) => b.props.label === 'Yolculuğu sil')!;
    press(del)();
    expect(actions.onDelete).toHaveBeenCalledWith(expect.objectContaining({ id: 4 }));
  });
});

describe('TripPage → TripEditSection wiring', () => {
  const edit = { next: null, actions: makeActions() };
  const sectionProps = (r: Parameters<typeof TripPage>[0]['route']) => {
    const el = flatten(TripPage({ trip: trip(), route: r, edit }));
    // TripEditSection is a local function component: flatten expands it; the split row tells canSplit.
    return all(el, 'NavRow').map((e) => e.props.value);
  };

  it('canSplit only once a route with >= 3 points is loaded', () => {
    expect(sectionProps({ status: 'loading' })).toEqual([]);
    expect(sectionProps({ status: 'error' })).toEqual([]);
    expect(sectionProps({ status: 'ready', points: route(2) })).toEqual(['trip-map:4']);
    expect(sectionProps({ status: 'ready', points: route(3) })).toEqual(['trip-map:4', 'split:4']);
  });

  it('no edit prop (previews): no question, no corrections', () => {
    const els = flatten(TripPage({ trip: trip({ status: 'uncertain' }), route: { status: 'loading' } }));
    expect(all(els, 'Disclosure')).toHaveLength(0);
    expect(all(els, 'PrimaryButton')).toHaveLength(0);
  });

  it.each(['confirmed', 'uncertain', 'recovered'] as const)('%s: what sits in Düzenle', (status) => {
    const edit = { next: trip({ id: 9 }), actions: makeActions(), hasUnlinkedPark: true };
    const els = flatten(TripPage({ trip: trip({ status }), route: { status: 'loading' }, edit }));
    const folded = all(flatten(all(els, 'Disclosure')[0].props.children as Parameters<typeof flatten>[0]), 'DestructiveButton').map((b) => b.props.label);
    expect(folded).toEqual([...(status === 'confirmed' ? ['Benim aracım değildi'] : []), 'Sonraki yolculukla birleştir', 'Yolculuğu sil']);
  });
});

describe('SplitPage', () => {
  const page = (r: RoutePoint[], index: number, t = trip()) => {
    const onSplit = jest.fn();
    const onIndexChange = jest.fn();
    return { els: flatten(SplitPage({ trip: t, route: r, index, onIndexChange, onSplit })), onSplit, onIndexChange };
  };

  it.each([[0], [1], [2]])('route of %i points: "not enough route" text, no map, no button', (n) => {
    const { els } = page(route(n), 1);
    expect(texts(els)).toEqual(['Bu yolculuğun rotası bölmek için yeterli değil.']);
    expect(all(els, 'RouteMap')).toHaveLength(0);
    expect(all(els, 'PrimaryButton')).toHaveLength(0);
  });

  it('slider over the inner points only; map highlights the chosen point', () => {
    const r = route(5);
    const { els, onIndexChange } = page(r, 2);
    const [slider] = all(els, 'RangeRow');
    expect(slider.props).toMatchObject({ value: 2, min: 1, max: 3 });
    expect(all(els, 'RouteMap')[0].props.highlight).toBe(r[2]);
    (slider.props.onChange as (i: number) => void)(3);
    expect(onIndexChange).toHaveBeenCalledWith(3);
  });

  it('preview shows both parts and "Burada böl" splits at the chosen index', () => {
    const t = trip({ endedAt: t0 + 4 * 60_000 });
    const { els, onSplit } = page(route(5), 2, t);
    const rows = Object.fromEntries(all(els, 'InfoRow').map((e) => [e.props.label, e.props.value as string]));
    expect(rows['1. yolculuk']).toMatch(/·/);
    expect(rows['2. yolculuk']).toMatch(/·/);
    press(all(els, 'PrimaryButton')[0])();
    expect(onSplit).toHaveBeenCalledWith(t, 2);
  });

  it('an index outside the inner points (stale state) shows no preview and no button', () => {
    const { els } = page(route(5), 4);
    expect(all(els, 'PrimaryButton')).toHaveLength(0);
  });
});

describe('FixParkPage', () => {
  const center = { latitude: 41.01, longitude: -40.01 };
  const render = (over: Partial<Parameters<typeof FixParkPage>[0]> = {}) => {
    const props = {
      center,
      picked: null,
      onPick: jest.fn(),
      onSave: jest.fn(),
      showUserLocation: true,
      ...over,
    };
    return { els: flatten(FixParkPage(props)), props };
  };

  it('nothing picked: map on the given centre, no save button', () => {
    const { els } = render();
    const [map] = all(els, 'PickPointMap');
    expect(map.props.camera).toEqual({ coordinates: center, zoom: 17 });
    expect(all(els, 'PrimaryButton')).toHaveLength(0);
  });

  it('a picked point: the camera stays put, save sends exactly that point', () => {
    const picked = { latitude: 41.02, longitude: -40.02 };
    const { els, props } = render({ picked });
    expect(all(els, 'PickPointMap')[0].props.camera).toEqual({ coordinates: center, zoom: 17 });
    expect(all(els, 'PickPointMap')[0].props.picked).toEqual(picked);
    const save = all(els, 'PrimaryButton');
    expect(save).toHaveLength(1);
    press(save[0])();
    expect(props.onSave).toHaveBeenCalledWith(picked);
  });

  it('tapping the map reports the point', () => {
    const { els, props } = render();
    (all(els, 'PickPointMap')[0].props.onPick as (p: unknown) => void)({ latitude: 41.03, longitude: -40.03 });
    expect(props.onPick).toHaveBeenCalledWith({ latitude: 41.03, longitude: -40.03 });
  });

  it('no centre (no park yet): world view', () => {
    expect(all(render({ center: null }).els, 'PickPointMap')[0].props.camera).toEqual({
      coordinates: { latitude: 0, longitude: 0 },
      zoom: 3,
    });
  });

  it('blue user dot and its hint only with location permission', () => {
    const on = render({ showUserLocation: true });
    expect(all(on.els, 'PickPointMap')[0].props.showUserLocation).toBe(true);
    expect(all(on.els, 'Section')[0].props.footer).toEqual(expect.stringContaining('Mavi nokta'));
    const off = render({ showUserLocation: false });
    expect(all(off.els, 'PickPointMap')[0].props.showUserLocation).toBe(false);
    expect(all(off.els, 'Section')[0].props.footer).not.toEqual(expect.stringContaining('Mavi nokta'));
  });
});

describe('splitPreview vs. the native split (DECISIONS: stored total shared by route length)', () => {
  const previewMetres = (t: TripRecord, r: RoutePoint[], index: number) =>
    all(flatten(SplitPage({ trip: t, route: r, index, onIndexChange: jest.fn(), onSplit: jest.fn() })), 'InfoRow').map((e) =>
      Number(/· (\d+) m$/.exec(e.props.value as string)?.[1]),
    );

  it('the stored total (larger than the thinned polyline) is shared in proportion', () => {
    expect(previewMetres(trip({ endedAt: t0 + 4 * 60_000, distanceMeters: 600 }), route(5), 2)).toEqual([300, 300]);
  });

  it('without a stored distance the polyline lengths are shown', () => {
    expect(previewMetres(trip({ endedAt: t0 + 4 * 60_000, distanceMeters: null }), route(5), 2)).toEqual([220, 220]);
  });
});

describe('SplitPage route state', () => {
  const text = (status: 'loading' | 'error' | 'ready', r: RoutePoint[]) =>
    all(
      flatten(SplitPage({ trip: trip({ endedAt: t0 + 4 * 60_000 }), route: r, status, index: 1, onIndexChange: jest.fn(), onSplit: jest.fn() })),
      'Txt',
    ).map((e) => e.props.children);

  it('loading and error are not reported as "not enough route"', () => {
    expect(text('loading', [])).toEqual(['Rota yükleniyor…']);
    expect(text('error', [])).toEqual(['Rota şu an okunamadı.']);
    expect(text('ready', [])).toEqual(['Bu yolculuğun rotası bölmek için yeterli değil.']);
  });
});

describe('hand-added trips and the add page (DECISIONS "Konumsuz mod araçları")', () => {
  it('a manual trip can only be deleted (no unconfirm, split or merge)', () => {
    const els = flatten(TripEditSection({ trip: trip({ source: 'manual' }), next: trip({ id: 9 }), canSplit: true, actions: makeActions() }));
    expect(labels(els)).toEqual(['Yolculuğu sil']);
    expect(all(els, 'NavRow')).toHaveLength(0);
  });

  it('pin page values carry the trip id', () => {
    expect(fixParkTripFromValue(fixParkValue(42))).toBe(42);
    expect(fixParkTripFromValue('fixpark')).toBeNull();
    expect(isFixParkValue('fixpark')).toBe(true);
    expect(isFixParkValue('fixpark:42')).toBe(true);
    expect(isFixParkValue('trip:42')).toBe(false);
  });

  const addPage = (problem: string | null) => {
    const props = {
      startedAt: t0,
      endedAt: t0 + 30 * 60_000,
      now: t0 + 31 * 60_000,
      problem,
      onStartChange: jest.fn(),
      onEndChange: jest.fn(),
      onKmChange: jest.fn(),
      onSave: jest.fn(),
    };
    return { els: flatten(AddTripPage(props)), props };
  };

  it('pickers cannot go past "now"; save when the form is valid', () => {
    const { els, props } = addPage(null);
    const pickers = all(els, 'DateTimeRow');
    expect(pickers.map((p) => p.props.label)).toEqual(['Başlangıç', 'Bitiş']);
    expect(pickers.every((p) => p.props.max === props.now)).toBe(true);
    press(all(els, 'PrimaryButton')[0])();
    expect(props.onSave).toHaveBeenCalled();
  });

  it('a problem replaces the save button with its text', () => {
    const { els } = addPage('Bitiş, başlangıçtan sonra olmalı.');
    expect(all(els, 'PrimaryButton')).toHaveLength(0);
    expect(all(els, 'Section').map((x) => x.props.footer)).toContain('Bitiş, başlangıçtan sonra olmalı.');
  });
});
