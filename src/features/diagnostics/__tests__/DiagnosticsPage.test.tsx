/**
 * DiagnosticsPage section logic (no renderer: design components are stubs, the element tree
 * is inspected, see src/__testutils__/elementTree.ts).
 */
import type { Diagnostics } from '../../../../modules/carcrumb-detection';
import { all, flatten, texts, type El } from '../../../__testutils__/elementTree';
import { DiagnosticsPage } from '../DiagnosticsPage';
import { carAudioProbeRows, diagnosticsGroups } from '../rows';

jest.mock('../../../design/components', () =>
  require('../../../__testutils__/elementTree').stubComponents([
    'Destination',
    'DestructiveButton',
    'FlagRow',
    'NavLabel',
    'NavRow',
    'SecondaryButton',
    'Section',
    'Txt',
  ]),
);

const diagnostics: Diagnostics = {
  engine: {
    started: true,
    state: 'IDLE',
    gpsActive: false,
    gpsRequested: false,
    geofenceActive: true,
    restGeofenceActive: false,
    carLinkConnected: false,
    traceRecording: true,
  },
  location: { authorization: 'always', accuracy: 'full', servicesEnabled: true },
  serviceSession: null,
  liveUpdates: null,
  motion: { available: true, authorization: 'authorized' },
  carLink: { route: 'carPlay', knownCarConnected: false },
};

const TRACES_TITLE = 'Kayıt dosyaları';
const PROBE_TITLE = 'Araç sesi denemesi';
const RECORDING_TITLE = 'Sensör kaydı';

type Props = Parameters<typeof DiagnosticsPage>[0];

function render(over: Partial<Props> = {}) {
  const props = {
    decisionLogValue: 'decision-log',
    diagnostics,
    traces: [] as string[],
    probe: 'idle' as Props['probe'],
    recording: { enabled: false } as Props['recording'],
    deleteFailed: false,
    onRefresh: jest.fn(),
    onShareTrace: jest.fn(),
    onProbe: jest.fn(),
    onSetRecording: jest.fn(),
    onDeleteTraces: jest.fn(),
    ...over,
  };
  const els = flatten(DiagnosticsPage(props));
  const sections = all(els, 'Section');
  const section = (title: string): El[] => {
    const s = sections.find((x) => x.props.title === title);
    if (!s) throw new Error(`no section ${title}`);
    return flatten(s.props.children);
  };
  return { props, els, sections, section, titles: sections.map((s) => s.props.title) };
}

const press = (el: El) => (el.props.onPress as () => void)();

describe('DiagnosticsPage', () => {
  it('no traces → no trace-files section; refresh, probe and recording sections always there', () => {
    const r = render();
    expect(r.titles).not.toContain(TRACES_TITLE);
    expect(r.titles).toEqual(expect.arrayContaining([PROBE_TITLE, RECORDING_TITLE]));
    expect(all(r.els, 'SecondaryButton').map((b) => b.props.label)).toEqual(['Şimdi yenile', 'Araç sesini dene', 'Kaydı aç (7 gün)']);
  });

  it('decision log link first, one section per diagnostics group, then refresh, probe and recording sections', () => {
    const r = render();
    const groups = diagnosticsGroups(diagnostics);
    expect(all(r.els, 'NavRow').map((e) => e.props.value)).toEqual(['decision-log']);
    expect(r.titles).toEqual([undefined, ...groups.map((g) => g.title), undefined, PROBE_TITLE, RECORDING_TITLE]);
    expect(all(r.els, 'FlagRow')).toHaveLength(groups.reduce((n, g) => n + g.rows.length, 0));
  });

  it('no diagnostics (engine not running) → explanation instead of flag rows, refresh still there', () => {
    const r = render({ diagnostics: null });
    expect(all(r.els, 'FlagRow')).toHaveLength(0);
    expect(texts(r.els)).toEqual([expect.stringContaining('algılama motoru çalışmıyor')]);
    expect(all(r.els, 'SecondaryButton')[0].props.label).toBe('Şimdi yenile');
  });

  it('refresh button calls onRefresh', () => {
    const r = render();
    press(all(r.els, 'SecondaryButton')[0]);
    expect(r.props.onRefresh).toHaveBeenCalledTimes(1);
  });

  it('traces → one share button per file (newest first, as given) with the privacy warning', () => {
    const traces = ['20261126-2.jsonl', '20261126-1.jsonl'];
    const r = render({ traces });
    const section = r.sections.find((s) => s.props.title === TRACES_TITLE);
    expect(section?.props.footer).toEqual(expect.stringContaining('Yalnızca kendin paylaş'));
    const buttons = flatten(section?.props.children).filter((e) => e.props.iconName === 'share');
    expect(buttons.map((b) => b.props.label)).toEqual(traces);
    press(buttons[1]);
    expect(r.props.onShareTrace).toHaveBeenCalledWith('20261126-1.jsonl');
  });

  describe('Araç sesi denemesi', () => {
    it('idle → only the button; pressing calls onProbe', () => {
      const r = render({ probe: 'idle' });
      const els = r.section(PROBE_TITLE);
      expect(all(els, 'FlagRow')).toHaveLength(0);
      expect(texts(els)).toEqual([]);
      const [button] = all(els, 'SecondaryButton');
      expect(button.props.label).toBe('Araç sesini dene');
      expect(button.props.iconName).toBe('carLink');
      press(button);
      expect(r.props.onProbe).toHaveBeenCalledTimes(1);
    });

    it('running → "Deneniyor…" and a second press does nothing', () => {
      const r = render({ probe: 'running' });
      const els = r.section(PROBE_TITLE);
      const [button] = all(els, 'SecondaryButton');
      expect(button.props.label).toBe('Deneniyor…');
      press(button);
      expect(r.props.onProbe).not.toHaveBeenCalled();
      expect(all(els, 'FlagRow')).toHaveLength(0);
    });

    it('failed → explanation, button can retry', () => {
      const r = render({ probe: 'failed' });
      const els = r.section(PROBE_TITLE);
      expect(texts(els)).toEqual(['Deneme yapılamadı.']);
      expect(all(els, 'FlagRow')).toHaveLength(0);
      const [button] = all(els, 'SecondaryButton');
      expect(button.props.label).toBe('Araç sesini dene');
      press(button);
      expect(r.props.onProbe).toHaveBeenCalledTimes(1);
    });

    it('result → the three probe rows (same as carAudioProbeRows), button stays for a re-run', () => {
      const result = { current: ['carPlay'], ambient: ['carPlay', 'bluetoothA2DP'], inputs: null };
      const r = render({ probe: result });
      const els = r.section(PROBE_TITLE);
      const rows = all(els, 'FlagRow').map((e) => ({ label: e.props.label, value: e.props.value }));
      expect(rows).toEqual(carAudioProbeRows(result));
      expect(rows).toEqual([
        { label: 'Şu anki çıkış', value: 'CarPlay' },
        { label: 'Sessiz oturumla çıkış', value: 'CarPlay, Bluetooth (ses)' },
        { label: 'Ses girişleri', value: 'Okunamadı' },
      ]);
      expect(texts(els)).toEqual([]);
      press(all(els, 'SecondaryButton')[0]);
      expect(r.props.onProbe).toHaveBeenCalledTimes(1);
    });

    it('footer says it does not interrupt audio or ask for the microphone', () => {
      const s = render().sections.find((x) => x.props.title === PROBE_TITLE)!;
      expect(s.props.footer).toEqual(expect.stringContaining('mikrofon izni istemez'));
    });
  });

  describe('Sensör kaydı', () => {
    it('off → "Kaydı aç (7 gün)" turns it on; no destructive button', () => {
      const r = render({ recording: { enabled: false } });
      const els = r.section(RECORDING_TITLE);
      expect(all(els, 'DestructiveButton')).toHaveLength(0);
      expect(all(els, 'FlagRow')).toHaveLength(0);
      const [button] = all(els, 'SecondaryButton');
      expect(button.props).toMatchObject({ label: 'Kaydı aç (7 gün)', iconName: 'record' });
      press(button);
      expect(r.props.onSetRecording).toHaveBeenCalledWith(true);
    });

    it('on with a date → Durum row "<gün ay> tarihine kadar açık" and "Kaydı kapat" (confirm "Kapat ve sil")', () => {
      const r = render({ recording: { enabled: true, until: new Date(2026, 11, 28, 12) } });
      const els = r.section(RECORDING_TITLE);
      expect(all(els, 'SecondaryButton')).toHaveLength(0);
      const [row] = all(els, 'FlagRow');
      expect(row.props.label).toBe('Durum');
      expect(row.props.value).toBe('28 Aralık tarihine kadar açık');
      const [button] = all(els, 'DestructiveButton');
      expect(button.props).toMatchObject({ label: 'Kaydı kapat', confirmLabel: 'Kapat ve sil' });
      expect(r.props.onSetRecording).not.toHaveBeenCalled();
      (button.props.onConfirm as () => void)();
      expect(r.props.onSetRecording).toHaveBeenCalledWith(false);
    });

    it('on without a date → "Açık"', () => {
      const els = render({ recording: { enabled: true, until: null } }).section(RECORDING_TITLE);
      expect(all(els, 'FlagRow')[0].props.value).toBe('Açık');
      expect(all(els, 'DestructiveButton')).toHaveLength(1);
    });

    it('unreadable (null) → explanation, no buttons', () => {
      const els = render({ recording: null }).section(RECORDING_TITLE);
      expect(texts(els)).toEqual(['Kayıt durumu okunamadı.']);
      expect(all(els, 'SecondaryButton')).toHaveLength(0);
      expect(all(els, 'DestructiveButton')).toHaveLength(0);
    });

    it('footer warns that the recording holds real location and is deleted on switch-off', () => {
      const s = render().sections.find((x) => x.props.title === RECORDING_TITLE)!;
      expect(s.props.footer).toEqual(expect.stringContaining('gerçek konum'));
      expect(s.props.footer).toEqual(expect.stringContaining('Kapatınca kayıtlar silinir'));
    });

    it('footer says trips deleted from the history stay in the trace files until they are deleted', () => {
      const s = render().sections.find((x) => x.props.title === RECORDING_TITLE)!;
      expect(s.props.footer).toEqual(
        expect.stringContaining('Geçmişten sildiğin yolculuklar da kayıt silinene kadar bu dosyalarda kalır.'),
      );
    });

    it('off with traces → "Kayıtları sil" (confirm "Sil"); confirming calls onDeleteTraces only', () => {
      const r = render({ recording: { enabled: false }, traces: ['20261126-1.jsonl'] });
      const els = r.section(RECORDING_TITLE);
      expect(all(els, 'SecondaryButton').map((b) => b.props.label)).toEqual(['Kaydı aç (7 gün)']);
      const buttons = all(els, 'DestructiveButton');
      expect(buttons).toHaveLength(1);
      expect(buttons[0].props).toMatchObject({
        label: 'Kayıtları sil',
        confirmTitle: 'Sensör kayıtları silinsin mi?',
        confirmLabel: 'Sil',
      });
      expect(r.props.onDeleteTraces).not.toHaveBeenCalled();
      (buttons[0].props.onConfirm as () => void)();
      expect(r.props.onDeleteTraces).toHaveBeenCalledTimes(1);
      expect(r.props.onSetRecording).not.toHaveBeenCalled();
    });

    it('on with traces → only "Kaydı kapat", no separate "Kayıtları sil"', () => {
      const els = render({ recording: { enabled: true, until: null }, traces: ['a.jsonl'] }).section(RECORDING_TITLE);
      expect(all(els, 'DestructiveButton').map((b) => b.props.label)).toEqual(['Kaydı kapat']);
    });

    it('unreadable state with traces → no delete button', () => {
      const els = render({ recording: null, traces: ['a.jsonl'] }).section(RECORDING_TITLE);
      expect(all(els, 'DestructiveButton')).toHaveLength(0);
    });

    it('deleteFailed with traces (off) → "Kayıtlar silinemedi. Tekrar dene." and the delete button stays for a retry', () => {
      const els = render({ deleteFailed: true, traces: ['a.jsonl'] }).section(RECORDING_TITLE);
      expect(texts(els)).toEqual(['Kayıtlar silinemedi. Tekrar dene.']);
      expect(all(els, 'DestructiveButton').map((b) => b.props.label)).toEqual(['Kayıtları sil']);
    });

    it.each([
      ['off', { enabled: false } as const],
      ['on', { enabled: true, until: null } as const],
      ['unreadable', null],
    ])('deleteFailed is shown when recording is %s; false → no message', (_, recording) => {
      const msg = 'Kayıtlar silinemedi. Tekrar dene.';
      expect(texts(render({ deleteFailed: true, recording }).section(RECORDING_TITLE))).toContain(msg);
      expect(texts(render({ deleteFailed: false, recording }).section(RECORDING_TITLE))).not.toContain(msg);
    });
  });
});
