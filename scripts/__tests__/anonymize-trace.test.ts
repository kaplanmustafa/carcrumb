// eslint-disable-next-line @typescript-eslint/no-require-imports
const { anonymizeLines, assertNoDeviceIdentifiers, SYNTHETIC } = require('../anonymize-trace.js') as {
  anonymizeLines: (lines: string[], random?: () => number, salt?: Buffer) => { lines: string[]; extent: number };
  assertNoDeviceIdentifiers: (records: unknown[]) => void;
  SYNTHETIC: { latitude: number; longitude: number };
};
// eslint-disable-next-line @typescript-eslint/no-require-imports
const { spawnSync } = require('node:child_process') as typeof import('node:child_process');
// eslint-disable-next-line @typescript-eslint/no-require-imports
const fs = require('node:fs') as typeof import('node:fs');
// eslint-disable-next-line @typescript-eslint/no-require-imports
const os = require('node:os') as typeof import('node:os');
// eslint-disable-next-line @typescript-eslint/no-require-imports
const path = require('node:path') as typeof import('node:path');

// A "real" trace somewhere far from the synthetic box (values are made up for the test).
const REAL = { lat: 52.52, lon: 13.405 };
const T0 = 1_800_000_000;
const loc = (dLat: number, dLon: number, t: number) =>
  JSON.stringify({
    event: {
      type: 'location',
      sample: { latitude: REAL.lat + dLat, longitude: REAL.lon + dLon, accuracy: 5, speed: 12, timestamp: t },
    },
    t,
  });

const input = [
  JSON.stringify({ event: { type: 'wake', source: 'visit' }, t: T0 }),
  loc(0, 0, T0 + 10),
  loc(0.009, 0, T0 + 70), // ~1 km north
  loc(0.009, 0.0147, T0 + 130), // then ~1 km east
  JSON.stringify({ event: { type: 'motion', activity: 'walking', startedAt: T0 + 125 }, t: T0 + 140 }),
  JSON.stringify({ restore: { savedAt: T0 + 100, state: { parked: { location: { latitude: REAL.lat, longitude: REAL.lon, accuracy: 5, speed: 0, timestamp: T0 } } }, version: 1 }, t: T0 + 150 }),
];

const haversine = (a: { latitude: number; longitude: number }, b: { latitude: number; longitude: number }) => {
  const r = (d: number) => (d * Math.PI) / 180;
  const h =
    Math.sin(r(b.latitude - a.latitude) / 2) ** 2 +
    Math.cos(r(a.latitude)) * Math.cos(r(b.latitude)) * Math.sin(r(b.longitude - a.longitude) / 2) ** 2;
  return 2 * 6_371_000 * Math.asin(Math.sqrt(h));
};

const samples = (lines: string[]) =>
  lines
    .map((l) => JSON.parse(l))
    .filter((r) => r.event?.type === 'location')
    .map((r) => r.event.sample as { latitude: number; longitude: number; timestamp: number; speed: number; accuracy: number });

describe('anonymize-trace', () => {
  const random = (() => {
    const values = [0.37, 0.5];
    let i = 0;
    return () => values[i++ % values.length];
  })();
  const { lines, extent } = anonymizeLines(input, random);
  const text = lines.join('\n');

  it('removes every trace of the real place', () => {
    expect(text).not.toContain('52.5');
    expect(text).not.toContain('13.4');
  });

  it('moves coordinates to the synthetic point, inside the CI box', () => {
    const first = samples(lines)[0];
    expect(first.latitude).toBeCloseTo(SYNTHETIC.latitude, 6);
    expect(first.longitude).toBeCloseTo(SYNTHETIC.longitude, 6);
    expect(extent).toBeLessThan(0.1);
  });

  it('keeps distances between points (replay behaves the same)', () => {
    const before = samples(input);
    const after = samples(lines);
    for (let i = 1; i < before.length; i++) {
      expect(haversine(after[i - 1], after[i])).toBeCloseTo(haversine(before[i - 1], before[i]), -0.3); // within ~1 m
    }
  });

  it('rewrites nested coordinates too (restore records)', () => {
    const restore = JSON.parse(lines[lines.length - 1]).restore.state.parked.location;
    expect(restore.latitude).toBeCloseTo(SYNTHETIC.latitude, 6);
  });

  it('moves the park and shifts every date inside shortTrip.evidence', () => {
    const park = { latitude: REAL.lat + 0.0036, longitude: REAL.lon, accuracy: 8, speed: -1, timestamp: T0 + 95 };
    const evidence = { session: T0 + 30, startedAt: T0, endedAt: T0 + 90, hadCarLink: false, park };
    const short = JSON.stringify({ event: { type: 'shortTrip', evidence }, t: T0 + 111 });
    const out = anonymizeLines([loc(0, 0, T0 + 10), short], () => 0.4).lines.map((l) => JSON.parse(l));
    const shift = out[1].t - (T0 + 111);
    expect(shift).toBeLessThan(0); // into the past
    expect(Number.isInteger(shift / 86_400)).toBe(true);
    const { park: moved, ...rest } = out[1].event.evidence;
    expect(rest).toEqual({ session: T0 + 30 + shift, startedAt: T0 + shift, endedAt: T0 + 90 + shift, hadCarLink: false });
    expect(moved).toMatchObject({ accuracy: 8, speed: -1, timestamp: T0 + 95 + shift });
    expect(Math.abs(moved.latitude - SYNTHETIC.latitude)).toBeLessThan(0.1);
    expect(Math.abs(moved.longitude - SYNTHETIC.longitude)).toBeLessThan(0.1);
    const real = JSON.parse(loc(0, 0, T0)).event.sample;
    expect(haversine(out[0].event.sample, moved)).toBeCloseTo(haversine(real, park), 0);
  });

  it('shifts all timestamps by whole days, keeping intervals; speed/accuracy untouched', () => {
    const before = samples(input);
    const after = samples(lines);
    const shift = after[0].timestamp - before[0].timestamp;
    expect(Math.abs(shift % 86_400)).toBe(0);
    expect(shift).toBeLessThanOrEqual(-30 * 86_400);
    const records = lines.map((l) => JSON.parse(l));
    records.forEach((r, i) => expect(r.t - JSON.parse(input[i]).t).toBe(shift));
    expect(JSON.parse(lines[4]).event.startedAt - (T0 + 125)).toBe(shift);
    expect(after.map((s) => [s.speed, s.accuracy])).toEqual(before.map((s) => [s.speed, s.accuracy]));
  });

  it('never echoes a broken line', () => {
    expect(() => anonymizeLines(['{"latitude": 52.52, "longitude": oops'])).toThrow('line 1: invalid JSON');
    try {
      anonymizeLines(['{"latitude": 52.52, "longitude": oops']);
    } catch (e) {
      expect(String(e)).not.toContain('52.52');
    }
  });
});

describe('anonymize-trace: locationSignal events (21 Dec 2026)', () => {
  it('copies degraded unchanged and only shifts the time', () => {
    const line = JSON.stringify({ event: { degraded: true, type: 'locationSignal' }, t: T0 });
    const [out] = anonymizeLines([line], () => 0.5, Buffer.from('s')).lines.map((l) => JSON.parse(l));
    expect(out.event).toEqual({ degraded: true, type: 'locationSignal' });
    expect((T0 - out.t) % 86_400).toBe(0);
  });
});

describe('anonymize-trace: steps events (21 Dec 2026)', () => {
  it('copies count unchanged and only shifts the time', () => {
    const line = JSON.stringify({ event: { count: 42, type: 'steps' }, t: T0 });
    const [out] = anonymizeLines([line], () => 0.5, Buffer.from('s')).lines.map((l) => JSON.parse(l));
    expect(out.event).toEqual({ count: 42, type: 'steps' });
    expect((T0 - out.t) % 86_400).toBe(0);
  });
});

describe('anonymize-trace: stopSteps events (2 Jan 2027)', () => {
  it('shifts since by the same days as the time and keeps count', () => {
    const line = JSON.stringify({ event: { count: 42, since: T0 - 900, type: 'stopSteps' }, t: T0 });
    const [out] = anonymizeLines([line], () => 0.5, Buffer.from('s')).lines.map((l) => JSON.parse(l));
    expect(out.event).toEqual({ count: 42, since: out.t - 900, type: 'stopSteps' });
    expect(out.t).toBeLessThan(T0);
  });
});

describe('anonymize-trace: pedometerAvailability events (21 Dec 2026)', () => {
  it('copies available unchanged and only shifts the time', () => {
    const line = JSON.stringify({ event: { available: true, type: 'pedometerAvailability' }, t: T0 });
    const [out] = anonymizeLines([line], () => 0.5, Buffer.from('s')).lines.map((l) => JSON.parse(l));
    expect(out.event).toEqual({ available: true, type: 'pedometerAvailability' });
    expect((T0 - out.t) % 86_400).toBe(0);
  });
});

describe('anonymize-trace: altitude events (21 Dec 2026)', () => {
  it('starts every stop from 0, keeps the differences within it and shifts the time', () => {
    const at = (dt: number, relativeMeters: number) => JSON.stringify({ event: { relativeMeters, type: 'altitude' }, t: T0 + dt });
    const outs = anonymizeLines([at(0, -40.25), at(15, -43.5), at(600, 12.5), at(610, 15)], () => 0.5, Buffer.from('s')).lines.map((l) => JSON.parse(l));
    expect(outs.map((o) => o.event)).toEqual([0, -3.25, 0, 2.5].map((relativeMeters) => ({ relativeMeters, type: 'altitude' })));
    const [out] = outs;
    expect((T0 - out.t) % 86_400).toBe(0);
    expect(out.t).toBeLessThan(T0);
  });
});

it('anonymize-trace deletes the raw height of a restored state', () => {
  const line = JSON.stringify({ restore: { stopEvidence: { altitudeBaseline: -41.5, floorChanged: false } }, t: T0 });
  const [out] = anonymizeLines([line], () => 0.5, Buffer.from('s')).lines.map((l) => JSON.parse(l));
  expect(out.restore).toEqual({ stopEvidence: { floorChanged: false } });
});

describe('anonymize-trace: audio route records (Bluetooth device names / ids)', () => {
  const route = (ports: object[], t: number) =>
    JSON.stringify({ route: { carLink: false, knownCarConnected: false, ports, reason: 'change' }, t });
  const adapter = (uid: string) => ({
    knownCar: false, name: "Ahmet's CarPlay Box", output: true, type: 'BluetoothA2DPOutput', uid,
  });
  const lines = [
    route([adapter('AA:BB:CC:DD:EE:FF-tacl'), { output: true, type: 'Speaker' }], T0),
    route([{ ...adapter('aa:bb:cc:dd:ee:ff-tsco'), type: 'BluetoothHFP' }], T0 + 60),
    route([adapter('11:22:33:44:55:66-tacl')], T0 + 120),
    route([{ output: true, type: 'CarAudio' }], T0 + 180),
  ];
  const run = (salt: Buffer) => anonymizeLines(lines, () => 0.5, salt).lines.map((l) => JSON.parse(l));
  const out = run(Buffer.from('salt-one'));
  const text = JSON.stringify(out);

  it('deletes device names and replaces ids with a per-file hash', () => {
    expect(text).not.toContain('Ahmet');
    expect(text).not.toContain('AA:BB');
    expect(text.toLowerCase()).not.toContain('aa:bb');
    expect(text).not.toContain('11:22');
    out.forEach((r) => r.route.ports.forEach((p: { name?: string }) => expect(p.name).toBeUndefined()));
  });

  it('keeps the same device the same (also across profiles), keeps the profile suffix and port types', () => {
    const a2dp = out[0].route.ports[0].uid as string;
    const hfp = out[1].route.ports[0].uid as string;
    expect(a2dp).toMatch(/^dev-[0-9a-f]{12}-tacl$/);
    expect(hfp).toMatch(/^dev-[0-9a-f]{12}-tsco$/);
    expect(a2dp.slice(0, 16)).toBe(hfp.slice(0, 16));
    expect(out[2].route.ports[0].uid.slice(0, 16)).not.toBe(a2dp.slice(0, 16));
    expect(out.map((r) => r.route.ports.map((p: { type: string }) => p.type))).toEqual([
      ['BluetoothA2DPOutput', 'Speaker'], ['BluetoothHFP'], ['BluetoothA2DPOutput'], ['CarAudio'],
    ]);
    expect(out[0].route.ports[1]).toEqual({ output: true, type: 'Speaker' });
  });

  it('uses a different pseudonym in another file (salt)', () => {
    const other = run(Buffer.from('salt-two'));
    expect(other[0].route.ports[0].uid).not.toBe(out[0].route.ports[0].uid);
  });
});

describe('anonymize-trace: final safety check (device names / MAC addresses left over)', () => {
  const MAC_TEXT = 'AA:BB:CC:DD:EE:FF';
  // A field the script does not know yet, carrying a MAC address (made-up value).
  const leaking = [
    JSON.stringify({ event: { type: 'wake', source: 'visit' }, t: T0 }),
    JSON.stringify({ route: { ports: [{ type: 'BluetoothA2DPOutput', portDescription: `Box ${MAC_TEXT}` }] }, t: T0 + 1 }),
  ];

  it('throws on a MAC-like address anywhere in the output, without echoing it', () => {
    expect(() => anonymizeLines(leaking, () => 0.5, Buffer.from('s'))).toThrow('line 2: MAC-like address');
    try {
      anonymizeLines(leaking, () => 0.5, Buffer.from('s'));
    } catch (e) {
      expect(String(e)).not.toContain('AA:BB');
      expect(String(e)).not.toContain('Box');
    }
    // Dash-separated too.
    expect(() => anonymizeLines([JSON.stringify({ x: 'aa-bb-cc-dd-ee-ff' })], () => 0.5)).toThrow('MAC-like address');
  });

  it('deletes name and deviceName fields; a leftover one is refused', () => {
    const out = anonymizeLines([JSON.stringify({ a: { deviceName: 'Ahmet', name: 'Ahmet', type: 'x' } })], () => 0.5).lines;
    expect(out.join('\n')).not.toContain('Ahmet');
    expect(() => assertNoDeviceIdentifiers([{ a: [{ deviceName: 'x' }] }])).toThrow('line 1: "deviceName" field');
    expect(() => assertNoDeviceIdentifiers([{}, { name: 'x' }])).toThrow('line 2: "name" field');
    expect(() => assertNoDeviceIdentifiers([{ uid: 'dev-0123456789ab-tacl', type: 'CarAudio', t: T0 }])).not.toThrow();
  });

  it('CLI: exits non-zero, writes no output and prints no record content', () => {
    const dir = fs.mkdtempSync(path.join(os.tmpdir(), 'carcrumb-anon-'));
    try {
      const input = path.join(dir, 'in.jsonl');
      const output = path.join(dir, 'out.jsonl');
      fs.writeFileSync(input, leaking.join('\n') + '\n');
      const result = spawnSync(process.execPath, [path.join(__dirname, '..', 'anonymize-trace.js'), input, output], {
        encoding: 'utf8',
      });
      expect(result.status).not.toBe(0);
      expect(fs.existsSync(output)).toBe(false);
      const printed = `${result.stdout}${result.stderr}`;
      expect(printed).toContain('MAC-like address');
      expect(printed).not.toContain('AA:BB');
      expect(printed).not.toContain('Box');
    } finally {
      fs.rmSync(dir, { recursive: true, force: true });
    }
  });
});
