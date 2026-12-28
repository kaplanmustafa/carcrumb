import type { AudioPortKind, Diagnostics } from '../../../../modules/carcrumb-detection';
import { carAudioProbeRows, diagnosticsGroups } from '../rows';

const base: Diagnostics = {
  engine: {
    started: true,
    state: 'DRIVING',
    gpsActive: true,
    gpsRequested: true,
    geofenceActive: false,
    restGeofenceActive: false,
    carLinkConnected: true,
    traceRecording: true,
  },
  location: { authorization: 'always', accuracy: 'full', servicesEnabled: true },
  serviceSession: {
    authorizationDenied: false,
    authorizationDeniedGlobally: false,
    authorizationRestricted: false,
    insufficientlyInUse: false,
    serviceSessionRequired: false,
    fullAccuracyDenied: false,
    alwaysAuthorizationDenied: false,
    authorizationRequestInProgress: false,
  },
  liveUpdates: {
    stationary: false,
    locationUnavailable: false,
    accuracyLimited: false,
    insufficientlyInUse: false,
    serviceSessionRequired: false,
  },
  motion: { available: true, authorization: 'authorized' },
  carLink: { route: 'carPlay', knownCarConnected: false },
};

const group = (d: Diagnostics, title: string) => diagnosticsGroups(d).find((g) => g.title === title)!;
const row = (d: Diagnostics, title: string, label: string) => group(d, title).rows.find((r) => r.label === label)!;
const warnings = (d: Diagnostics) => diagnosticsGroups(d).flatMap((g) => g.rows.filter((r) => r.warn).map((r) => r.label));

describe('diagnosticsGroups', () => {
  it('a healthy driving engine shows no warnings', () => {
    expect(warnings(base)).toEqual([]);
    expect(row(base, 'Motor', 'Durum').value).toBe('Sürüşte');
  });

  it('warns when GPS is wanted but not running (restart pending / no permission)', () => {
    const d = { ...base, engine: { ...base.engine, gpsActive: false } };
    expect(row(d, 'Motor', 'GPS isteniyor').warn).toBe(true);
    expect(group(d, 'Motor').footer).toMatch(/GPS isteniyor/);
  });

  it('anything below Always is a warning for automatic detection', () => {
    const d = { ...base, location: { ...base.location, authorization: 'whenInUse' as const } };
    expect(row(d, 'Konum', 'Yetki')).toEqual({ label: 'Yetki', value: 'Kullanırken', warn: true });
  });

  it('flags iOS session problems such as insufficientlyInUse', () => {
    const d = { ...base, serviceSession: { ...base.serviceSession!, insufficientlyInUse: true } };
    expect(warnings(d)).toContain('Yetersiz kullanım (insufficientlyInUse)');
  });

  it('informational flags are not warnings', () => {
    const d = {
      ...base,
      serviceSession: { ...base.serviceSession!, authorizationRequestInProgress: true },
      liveUpdates: { ...base.liveUpdates!, stationary: true },
    };
    expect(warnings(d)).toEqual([]);
  });

  it('explains empty groups instead of hiding them', () => {
    const d = { ...base, serviceSession: null, liveUpdates: null };
    expect(group(d, 'Konum oturumu (iOS)').rows).toEqual([]);
    expect(group(d, 'Konum oturumu (iOS)').footer).toBeTruthy();
    expect(group(d, 'Canlı konum (sürüşte)').footer).toBe('GPS kapalıyken boş.');
  });

  it.each([
    ['carPlay', 'CarPlay'],
    ['bluetooth', 'Bluetooth'],
    ['speaker', 'Hoparlör'],
    ['other', 'Diğer'],
  ] as const)('audio route %s → "Ses çıkışı" %s (not a warning)', (route, label) => {
    const d = { ...base, carLink: { route, knownCarConnected: false } };
    expect(row(d, 'Motor', 'Ses çıkışı')).toEqual({ label: 'Ses çıkışı', value: label });
    expect(warnings(d)).toEqual([]);
  });

  it('"Kayıtlı araç cihazı bağlı" follows knownCarConnected, right after the audio route', () => {
    expect(row(base, 'Motor', 'Kayıtlı araç cihazı bağlı')).toEqual({ label: 'Kayıtlı araç cihazı bağlı', value: 'Hayır' });
    const on = { ...base, carLink: { route: 'bluetooth' as const, knownCarConnected: true } };
    expect(row(on, 'Motor', 'Kayıtlı araç cihazı bağlı').value).toBe('Evet');
    const labels = group(on, 'Motor').rows.map((r) => r.label);
    expect(labels.indexOf('Kayıtlı araç cihazı bağlı')).toBe(labels.indexOf('Ses çıkışı') + 1);
  });

  it('"Bekleme çemberi" follows restGeofenceActive', () => {
    expect(row(base, 'Motor', 'Bekleme çemberi').value).toBe('Hayır');
    const on = { ...base, engine: { ...base.engine, restGeofenceActive: true } };
    expect(row(on, 'Motor', 'Bekleme çemberi').value).toBe('Evet');
  });

  it('never contains coordinates (only labels and Turkish values)', () => {
    const text = JSON.stringify(diagnosticsGroups(base));
    expect(text).not.toMatch(/-?\d+\.\d{3,}/);
  });
});

describe('carAudioProbeRows', () => {
  const values = (current: string[], ambient: string[] | null, inputs: string[] | null) =>
    carAudioProbeRows({ current, ambient, inputs }).map((r) => r.value);

  it('three labelled rows in order, never a warning', () => {
    const rows = carAudioProbeRows({ current: ['speaker'], ambient: ['speaker'], inputs: ['other'] });
    expect(rows.map((r) => r.label)).toEqual(['Şu anki çıkış', 'Sessiz oturumla çıkış', 'Ses girişleri']);
    expect(rows.some((r) => r.warn)).toBe(false);
  });

  it('null → "Okunamadı", [] → "Yok"', () => {
    expect(values([], null, null)).toEqual(['Yok', 'Okunamadı', 'Okunamadı']);
    expect(values([], [], [])).toEqual(['Yok', 'Yok', 'Yok']);
  });

  it('unknown kind (bridge newer than the app) → "Diğer"', () => {
    expect(values(['someFuturePort'], ['carPlay', 'mystery'], null)).toEqual(['Diğer', 'CarPlay, Diğer', 'Okunamadı']);
  });

  const labels: readonly (readonly [AudioPortKind, string])[] = [
    ['carPlay', 'CarPlay'],
    ['bluetoothA2DP', 'Bluetooth (ses)'],
    ['bluetoothHFP', 'Bluetooth (telefon)'],
    ['bluetoothLE', 'Bluetooth LE'],
    ['speaker', 'Hoparlör'],
    ['receiver', 'Ahize'],
    ['headphones', 'Kulaklık'],
    ['usb', 'USB'],
    ['airPlay', 'AirPlay'],
    ['hdmi', 'HDMI'],
    ['other', 'Diğer'],
  ];
  it.each(labels)('%s → %s', (kind, label) => {
    expect(values([kind], null, null)[0]).toBe(label);
  });

  it('several ports are joined in the given order', () => {
    expect(values(['bluetoothHFP', 'carPlay'], null, null)[0]).toBe('Bluetooth (telefon), CarPlay');
  });
});
