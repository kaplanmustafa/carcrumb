#!/usr/bin/env node
/**
 * Anonymises a CarCrumb sensor trace (JSON Lines) BEFORE it leaves your computer —
 * e.g. before giving it to an AI assistant or turning it into a test fixture.
 * Runs locally, makes no network calls.
 *
 *   node scripts/anonymize-trace.js <input.jsonl> <output.jsonl>
 *
 * What it does:
 * - Coordinates: every object with numeric `latitude` + `longitude` is converted to local
 *   metres around the first coordinate of the file, rotated by a random angle, and placed
 *   around the synthetic point 41.0 / -40.0 (open Atlantic). Distances between points are
 *   kept (to well under a metre over a city-sized area), so the state machine replays the
 *   same way; the real place and the real road shape's orientation are gone.
 *   Also nested ones, e.g. `shortTrip.evidence.park` ("Çok kısa yolculuk", 28 Dec 2026).
 * - Time: every epoch-seconds value (1e9..1e10) is shifted by a random whole number of days
 *   (30..400), so intervals and time of day stay, the real date does not
 *   (also nested: `shortTrip.evidence` `session`, `startedAt`, `endedAt`).
 * - Devices (route records, 20 Dec 2026): every `name` field (Bluetooth device name, e.g.
 *   "Ahmet's CarPlay") is deleted. Every `uid` field (Bluetooth device id, a MAC address
 *   like "AA:BB:CC:DD:EE:FF-tacl") is replaced by "dev-" + a hash that is stable within this
 *   file only (random per-file salt): the same device stays the same device in the output,
 *   but cannot be matched across files or to the real address. A profile suffix after the
 *   address ("-tacl", "-tsco", …) is kept: it tells A2DP and HFP apart and identifies nobody.
 *   Port types (CarAudio, BluetoothA2DPOutput, BluetoothHFP, Speaker, …) stay.
 *   `deviceName` fields are deleted the same way.
 * - Heights: `relativeMeters` of `altitude` events starts from 0 at every stop (the raw zero is
 *   the start of the drive, so it would tell the height between two real places). Differences
 *   within a stop, all the state machine uses, stay. `altitudeBaseline` (restored state) is deleted.
 * - Everything else (speed, accuracy, motion activity, car link, port types;
 *   `locationSignal` events with `degraded`: GPS unavailable / accuracy limited; `steps` events
 *   with `count`: CMPedometer step count since it started; `count` of `stopSteps`; `pedometerAvailability` events with
 *   `available`: step counting available and authorized) is copied unchanged.
 * - Safety check: if a `name` / `deviceName` key or a MAC-like address
 *   (`xx:xx:xx:xx:xx:xx` / `xx-xx-…`) is still anywhere in the result (e.g. a new trace field
 *   this script does not know yet), it fails with exit code 1, writes nothing and prints only
 *   the line number and the kind of leftover, never the content.
 *
 * Limits: the route's *shape* survives rotation; a long, distinctive route could in theory be
 * matched to a road network. Share the shortest segment that shows the problem.
 */
'use strict';

const fs = require('node:fs');
const crypto = require('node:crypto');

const EARTH_RADIUS = 6_371_000;
const SYNTHETIC = { latitude: 41.0, longitude: -40.0 };
const SYNTHETIC_BOX = 0.1; // CI fixture box (CLAUDE.md); larger outputs must be cut before use as fixtures
const DAY = 86_400;

const rad = (d) => (d * Math.PI) / 180;
const deg = (r) => (r * 180) / Math.PI;

const MAC = /^([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}/;
/** A MAC-like address anywhere in the output (final safety check). */
const MAC_ANYWHERE = /([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}/;
/** Keys holding device names; deleted, and must not survive (final safety check). */
const NAME_KEYS = new Set(['name', 'deviceName']);

/**
 * Final safety check on the anonymised records: throws if a device-name key or a MAC-like
 * address is still present anywhere (keys or values). The message never contains record
 * content, only the line number and what kind of leftover was found.
 */
function assertNoDeviceIdentifiers(records) {
  records.forEach((record, i) => {
    let found = null;
    const visit = (v) => {
      if (found) return;
      if (typeof v === 'string') {
        if (MAC_ANYWHERE.test(v)) found = 'MAC-like address';
        return;
      }
      if (Array.isArray(v)) return v.forEach(visit);
      if (!v || typeof v !== 'object') return;
      for (const [k, child] of Object.entries(v)) {
        if (NAME_KEYS.has(k)) found = `"${k}" field`;
        else if (MAC_ANYWHERE.test(k)) found = 'MAC-like address';
        if (found) return;
        visit(child);
      }
    };
    visit(record);
    if (found) throw new Error(`line ${i + 1}: ${found} left after anonymising; output not written`);
  });
}

/** Per-file pseudonym for a device id; keeps a non-identifying profile suffix after a MAC. */
function makeDeviceHasher(salt) {
  return (uid) => {
    const match = MAC.exec(uid);
    const id = match ? match[0].toUpperCase().replace(/-/g, ':') : uid;
    const suffix = match ? uid.slice(match[0].length) : '';
    const hash = crypto.createHmac('sha256', salt).update(id).digest('hex').slice(0, 12);
    // A suffix is kept only when it looks like a short profile tag, never free text.
    return `dev-${hash}${/^[-_][A-Za-z0-9]{1,8}$/.test(suffix) ? suffix : ''}`;
  };
}

function isEpochSeconds(key, value) {
  return typeof value === 'number' && value >= 1e9 && value <= 1e10 && key !== 'latitude' && key !== 'longitude';
}

function findOrigin(value) {
  if (Array.isArray(value)) {
    for (const v of value) {
      const o = findOrigin(v);
      if (o) return o;
    }
  } else if (value && typeof value === 'object') {
    if (typeof value.latitude === 'number' && typeof value.longitude === 'number') {
      return { latitude: value.latitude, longitude: value.longitude };
    }
    for (const v of Object.values(value)) {
      const o = findOrigin(v);
      if (o) return o;
    }
  }
  return null;
}

/** Equirectangular local projection: exact enough (< 0.1 %) within tens of kilometres. */
function makeTransform(origin, angle) {
  const cosOrigin = Math.cos(rad(origin.latitude));
  const cosTarget = Math.cos(rad(SYNTHETIC.latitude));
  const cosA = Math.cos(angle);
  const sinA = Math.sin(angle);
  return ({ latitude, longitude }) => {
    const east = rad(longitude - origin.longitude) * EARTH_RADIUS * cosOrigin;
    const north = rad(latitude - origin.latitude) * EARTH_RADIUS;
    const e2 = east * cosA - north * sinA;
    const n2 = east * sinA + north * cosA;
    return {
      latitude: SYNTHETIC.latitude + deg(n2 / EARTH_RADIUS),
      longitude: SYNTHETIC.longitude + deg(e2 / (EARTH_RADIUS * cosTarget)),
    };
  };
}

function rewrite(value, transform, timeShift, hashDevice) {
  if (Array.isArray(value)) return value.map((v) => rewrite(v, transform, timeShift, hashDevice));
  if (!value || typeof value !== 'object') return value;
  const out = {};
  for (const [k, v] of Object.entries(value)) {
    if (NAME_KEYS.has(k)) continue; // device names: deleted
    if (k === 'altitudeBaseline') continue; // restored state: raw height; optional, cleared by the app too
    if (k === 'uid') {
      out[k] = typeof v === 'string' ? hashDevice(v) : 'dev-unknown';
      continue;
    }
    out[k] = isEpochSeconds(k, v) ? v + timeShift : rewrite(v, transform, timeShift, hashDevice);
  }
  if (typeof value.latitude === 'number' && typeof value.longitude === 'number') {
    Object.assign(out, transform(value));
  }
  return out;
}

/** The app sends an altitude at least every 15 s during a stop; a longer pause is another stop. */
const ALTITUDE_GAP_S = 60;

/** Changes `records`: every stop's altitudes become relative to its first one. */
function rebaseAltitudes(records) {
  let zero = 0;
  let last = -Infinity;
  for (const { t, event } of records) {
    if (event?.type !== 'altitude' || typeof event.relativeMeters !== 'number') continue;
    if (!(t - last <= ALTITUDE_GAP_S)) zero = event.relativeMeters;
    last = t;
    event.relativeMeters -= zero;
  }
}

/**
 * Anonymises the lines of a trace. `random` and the device-id `salt` are injectable for tests;
 * both default to crypto (a new salt per call, i.e. per file).
 * Returns the new lines and the largest distance (degrees) from the synthetic point.
 */
function anonymizeLines(
  lines,
  random = () => crypto.randomInt(0, 1_000_000) / 1_000_000,
  salt = crypto.randomBytes(32),
) {
  const records = lines.filter((l) => l.trim() !== '').map((l, i) => {
    try {
      return JSON.parse(l);
    } catch {
      throw new Error(`line ${i + 1}: invalid JSON`); // never echo the line: it may hold coordinates
    }
  });
  rebaseAltitudes(records);
  const origin = records.map(findOrigin).find(Boolean) ?? SYNTHETIC;
  const transform = makeTransform(origin, random() * 2 * Math.PI);
  const timeShift = -(30 + Math.floor(random() * 371)) * DAY;
  const hashDevice = makeDeviceHasher(salt);
  let extent = 0;
  const rewrittenRecords = records.map((r) => rewrite(r, transform, timeShift, hashDevice));
  assertNoDeviceIdentifiers(rewrittenRecords); // throws before anything is written
  const out = rewrittenRecords.map((rewritten) => {
    const visit = (v) => {
      if (Array.isArray(v)) return v.forEach(visit);
      if (!v || typeof v !== 'object') return;
      if (typeof v.latitude === 'number' && typeof v.longitude === 'number') {
        extent = Math.max(extent, Math.abs(v.latitude - SYNTHETIC.latitude), Math.abs(v.longitude - SYNTHETIC.longitude));
      }
      Object.values(v).forEach(visit);
    };
    visit(rewritten);
    return JSON.stringify(rewritten);
  });
  return { lines: out, extent };
}

module.exports = { anonymizeLines, assertNoDeviceIdentifiers, SYNTHETIC, SYNTHETIC_BOX };

if (require.main === module) {
  const [input, output] = process.argv.slice(2);
  if (!input || !output) {
    console.error('usage: node scripts/anonymize-trace.js <input.jsonl> <output.jsonl>');
    process.exit(2);
  }
  if (input === output) {
    console.error('output must be a different file');
    process.exit(2);
  }
  try {
    const { lines, extent } = anonymizeLines(fs.readFileSync(input, 'utf8').split(/\r?\n/));
    fs.writeFileSync(output, lines.join('\n') + '\n');
    console.log(`anonymised ${lines.length} records → ${output}`);
    if (extent > SYNTHETIC_BOX) {
      console.log(`note: route spans ±${extent.toFixed(3)}° (> ±${SYNTHETIC_BOX}°); cut it to the relevant part before using it as a fixture`);
    }
  } catch (e) {
    console.error(`failed: ${e instanceof Error ? e.message : 'unknown error'}`);
    process.exit(1);
  }
}
