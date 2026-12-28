import { readdirSync, readFileSync } from 'node:fs';
import { join } from 'node:path';

import { statePresentation } from '../../features/detection/presentation';
import { formatDateTime, formatDayMonth, formatDistance, formatDuration, formatTime } from '../../features/trips/format';
import { dictionaries, formatTagFor, interpolate, LOCALES, locale, matchLocale, resolveLocale, setLocale, t, type AppLocale } from '..';
import { tr } from '../tr';
import type { PluralCategory, PluralForms } from '../types';

const ALL_CATEGORIES: readonly PluralCategory[] = ['zero', 'one', 'two', 'few', 'many', 'other'];
const isPlural = (v: unknown): v is PluralForms => typeof v === 'object' && v !== null;
const placeholders = (s: string) => [...s.matchAll(/\{(\w+)\}/g)].map((m) => m[1]).sort();
const unique = (xs: string[]) => [...new Set(xs)].sort();
const trKeys = Object.keys(tr).sort();
const others = LOCALES.filter((l) => l !== 'tr');

afterEach(() => setLocale('tr', 'tr-TR'));

describe('dictionaries', () => {
  it('cover all ten languages', () => {
    expect([...LOCALES].sort()).toEqual(['ar', 'de', 'en', 'es', 'fr', 'it', 'ja', 'pt-BR', 'tr', 'zh-Hans']);
    expect(Object.keys(dictionaries).sort()).toEqual([...LOCALES].sort());
    expect(dictionaries.tr).toBe(tr);
  });

  it.each(others)('%s has exactly the keys of tr (none missing, none extra)', (l) => {
    expect(Object.keys(dictionaries[l]).sort()).toEqual(trKeys);
  });

  it.each(LOCALES)('%s has no empty strings', (l) => {
    for (const [key, value] of Object.entries(dictionaries[l])) {
      const texts = isPlural(value) ? Object.values(value) : [value];
      for (const text of texts) expect({ key, empty: (text as string).trim() === '' }).toEqual({ key, empty: false });
    }
  });

  it.each(others)('%s keeps plain strings plain and plurals plural, like tr', (l) => {
    for (const key of trKeys) {
      const k = key as keyof typeof tr;
      expect({ key, plural: isPlural(dictionaries[l][k]) }).toEqual({ key, plural: isPlural(tr[k]) });
    }
  });

  it.each(others)('%s uses the same {placeholders} as tr', (l) => {
    for (const key of trKeys) {
      const k = key as keyof typeof tr;
      const source = tr[k];
      const target = dictionaries[l][k];
      if (!isPlural(source) || !isPlural(target)) {
        expect({ key, p: placeholders(target as string) }).toEqual({ key, p: placeholders(source as string) });
        continue;
      }
      const sourceSet = unique(Object.values(source).flatMap((s) => placeholders(s as string)));
      // `other` carries every placeholder; a specific form may spell the number out (Arabic "رحلة واحدة").
      expect({ key, p: unique(placeholders(target.other)) }).toEqual({ key, p: sourceSet });
      for (const form of Object.values(target)) {
        for (const p of placeholders(form as string)) expect(sourceSet).toContain(p);
      }
    }
  });

  it.each(LOCALES)('%s has every plural category its language needs, and only real ones', (l) => {
    const needed = new Intl.PluralRules(l).resolvedOptions().pluralCategories as PluralCategory[];
    for (const [key, value] of Object.entries(dictionaries[l])) {
      if (!isPlural(value)) continue;
      for (const c of needed) expect({ key, category: c, present: c in value }).toEqual({ key, category: c, present: true });
      for (const c of Object.keys(value)) expect(ALL_CATEGORIES).toContain(c);
    }
  });

  it.each(others)('%s keeps the app name and privacy terms', (l) => {
    const d = dictionaries[l];
    expect(d['permission.location.explanation']).toContain('CarCrumb');
    expect(d['permission.location.explanation']).toContain('iPhone');
    // French: the Maps app is called "Plans".
    expect(d['home.directionsNote']).toMatch(/Apple|Plans/);
  });
});

describe('t()', () => {
  it('returns the Turkish source in tests by default', () => {
    expect(locale).toBe('tr');
    expect(t('common.continue')).toBe('Devam');
  });

  it('interpolates and picks plural forms per language', () => {
    expect(t('home.car.body', { count: 3, name: 'Araba' })).toBe(
      'Telefonun 3 yolculukta “Araba” cihazına bağlıydı. Bu cihaz aracına mı ait?',
    );
    setLocale('en');
    expect(t('home.car.body', { count: 1, name: 'Car' })).toContain('on 1 trip.');
    expect(t('home.car.body', { count: 4, name: 'Car' })).toContain('on 4 trips.');
    setLocale('ar');
    expect(t('home.car.body', { count: 2, name: 'X' })).toContain('رحلتين');
    expect(t('home.car.body', { count: 5, name: 'X' })).toContain('5 رحلات');
    setLocale('ja');
    expect(t('home.car.body', { count: 7, name: 'X' })).toContain('7回');
  });

  it('leaves unknown placeholders alone', () => {
    expect(interpolate('{a} {b}', { a: 1 })).toBe('1 {b}');
  });

  it('module tables follow the language', () => {
    expect(statePresentation.PARKED.title).toBe('Park edildi');
    setLocale('de');
    expect(statePresentation.PARKED.title).toBe('Geparkt');
    setLocale('en');
    expect(Object.values(statePresentation).map((p) => p.title)).toContain('Driving');
  });

  it('numbers use the language’s decimal separator', () => {
    expect(formatDistance(12_400)).toBe('12,4 km');
    setLocale('en', 'en-US');
    expect(formatDistance(12_400)).toBe('12.4 km');
    expect(formatDuration(65 * 60_000)).toBe('1 h 5 min');
    setLocale('de', 'de-DE');
    expect(formatDistance(12_400)).toBe('12,4 km');
  });
});

describe('locale resolution', () => {
  it.each<[string, AppLocale | null]>([
    ['tr-TR', 'tr'],
    ['en-US', 'en'],
    ['en-GB', 'en'],
    ['de-AT', 'de'],
    ['fr-CA', 'fr'],
    ['es-MX', 'es'],
    ['it-IT', 'it'],
    ['pt-BR', 'pt-BR'],
    ['pt-PT', 'pt-BR'],
    ['pt', 'pt-BR'],
    ['ar-SA', 'ar'],
    ['ar-EG', 'ar'],
    ['ja-JP', 'ja'],
    ['zh-Hans-CN', 'zh-Hans'],
    ['zh-Hans', 'zh-Hans'],
    ['zh-CN', 'zh-Hans'],
    ['zh-SG', 'zh-Hans'],
    ['zh', 'zh-Hans'],
    ['zh-Hant-TW', null],
    ['zh-TW', null],
    ['zh-HK', null],
    ['ko-KR', null],
    ['nl-NL', null],
    ['', null],
  ])('%s → %s', (tag, expected) => expect(matchLocale(tag)).toBe(expected));

  it('formats Arabic as ar-AE and Saudi regions without region (Gregorian calendar, Latin digits)', () => {
    expect(resolveLocale(['ar-SA'])).toEqual({ locale: 'ar', formatTag: 'ar-AE' });
    expect(resolveLocale(['ar-EG'])).toEqual({ locale: 'ar', formatTag: 'ar-AE' });
    expect(resolveLocale(['ar'])).toEqual({ locale: 'ar', formatTag: 'ar-AE' });
    expect(resolveLocale(['en-SA'])).toEqual({ locale: 'en', formatTag: 'en' });
    expect(formatTagFor('fr', 'fr_CA')).toBe('fr-CA');
    expect(formatTagFor('zh-Hans', 'zh-Hans-CN')).toBe('zh-Hans-CN');
  });

  it('takes the first supported preferred language, else English', () => {
    expect(resolveLocale(['de-DE', 'tr-TR'])).toEqual({ locale: 'de', formatTag: 'de-DE' });
    expect(resolveLocale(['ko-KR', 'tr-TR'])).toEqual({ locale: 'tr', formatTag: 'tr-TR' });
    expect(resolveLocale(['zh-Hant-TW', 'ja-JP'])).toEqual({ locale: 'ja', formatTag: 'ja-JP' });
    expect(resolveLocale(['ko-KR', 'nl-NL'])).toEqual({ locale: 'en', formatTag: 'en' });
    expect(resolveLocale([])).toEqual({ locale: 'en', formatTag: 'en' });
  });
});

describe('dates and times', () => {
  // 8 January 2026, 01:05 local time: catches "de las"/"dell’" style grammar and day padding.
  const at = new Date(2026, 0, 8, 1, 5).getTime();

  it('follow the device 12/24-hour setting', () => {
    setLocale('en', 'en-US', true);
    expect(formatTime(at)).toBe('01:05');
    setLocale('en', 'en-US', false);
    expect(formatTime(at)).toMatch(/^0?1:05\sAM$/);
    setLocale('tr', 'tr-TR', null);
    expect(formatTime(at)).toBe('01:05');
  });

  it('Arabic uses Latin digits and the Gregorian calendar (ar-AE)', () => {
    setLocale('ar', resolveLocale(['ar-SA']).formatTag);
    const text = `${formatDateTime(at)} ${formatDayMonth(new Date(at))} ${formatDistance(12_400)}`;
    expect(text).not.toMatch(/[\u0660-\u0669\u06F0-\u06F9]/);
    expect(text).toContain('8');
    expect(text).toContain('يناير');
  });

  it('es-MX and en-US show day 8 and 01:05 / 1:05', () => {
    setLocale('es', 'es-MX', true);
    expect(formatDateTime(at)).toMatch(/8.*01:05/);
    setLocale('en', 'en-US', null);
    expect(formatDateTime(at)).toMatch(/8.*1:05/);
  });
});

describe('copy rules', () => {
  const values = (l: AppLocale): string[] =>
    Object.values(dictionaries[l]).flatMap((v) => (isPlural(v) ? (Object.values(v) as string[]) : [v as string]));
  const ROOT = join(__dirname, '..', '..', '..');
  const localeFiles = readdirSync(join(ROOT, 'locales')).filter((f) => f.endsWith('.json'));
  const nativeStrings = (lang: string): string[] => {
    const walk = (v: unknown): string[] => (typeof v === 'string' ? [v] : Object.values(v as object).flatMap(walk));
    return walk(JSON.parse(readFileSync(join(ROOT, 'locales', `${lang}.json`), 'utf8')));
  };
  const listings = JSON.parse(readFileSync(join(ROOT, 'docs', 'store', 'listings.json'), 'utf8')) as Record<
    string,
    { name: string; subtitle: string; keywords: string; promo: string; description: string[] }
  >;
  const listingStrings = (l: string) => {
    const x = listings[l];
    return [x.name, x.subtitle, x.keywords, x.promo, ...x.description];
  };

  it('French says "vous" everywhere (app, permission texts, store page)', () => {
    const tu = /(^|[\s(«“'])(tu|te|toi|ton|ta|tes)(?=[\s,.;:!?»”)]|$)|(^|[\s(«“])t’/i;
    for (const s of [...values('fr'), ...nativeStrings('fr'), ...listingStrings('fr')]) expect({ s, tu: tu.test(s) }).toEqual({ s, tu: false });
  });

  it('German says "du" everywhere (no Sie / Ihr / Ihnen)', () => {
    const sie = /\b(Sie|Ihnen|Ihr|Ihre|Ihren|Ihrem|Ihrer|Ihres)\b/;
    for (const s of [...values('de'), ...nativeStrings('de'), ...listingStrings('de')]) expect({ s, sie: sie.test(s) }).toEqual({ s, sie: false });
  });

  it.each(LOCALES)('%s: the "Possible parking" hint quotes the confirm button exactly', (l) => {
    expect(dictionaries[l]['park.unlinked.hint']).toContain(dictionaries[l]['edit.confirmMine']);
  });

  it('the uncertain-trip note does not claim that no parking spot was saved (it is saved as "Olası park")', () => {
    expect(t('trip.status.uncertainNote')).not.toContain('park');
  });

  it('locales/*.json: the ten languages, identical keys, no empty values', () => {
    expect(localeFiles.map((f) => f.replace('.json', '')).sort()).toEqual([...LOCALES].sort());
    const keyPaths = (v: unknown, prefix = ''): string[] =>
      typeof v === 'string' ? [prefix] : Object.entries(v as object).flatMap(([k, x]) => keyPaths(x, `${prefix}/${k}`));
    const shape = (lang: string) => keyPaths(JSON.parse(readFileSync(join(ROOT, 'locales', `${lang}.json`), 'utf8'))).sort();
    for (const l of LOCALES) {
      expect({ l, keys: shape(l) }).toEqual({ l, keys: shape('tr') });
      for (const s of nativeStrings(l)) expect(s.trim()).not.toBe('');
    }
  });

  it('docs/store/listings.json: every non-Turkish language, within App Store limits', () => {
    expect(Object.keys(listings).sort()).toEqual(LOCALES.filter((l) => l !== 'tr').sort());
    const chars = (s: string) => [...s].length;
    for (const [l, x] of Object.entries(listings)) {
      expect(Object.keys(x).sort()).toEqual(['description', 'keywords', 'name', 'promo', 'subtitle']);
      for (const s of [x.name, x.subtitle, x.keywords, x.promo]) expect({ l, empty: s.trim() === '' }).toEqual({ l, empty: false });
      expect({ l, name: chars(x.name) <= 30 }).toEqual({ l, name: true });
      expect({ l, subtitle: chars(x.subtitle) <= 30 }).toEqual({ l, subtitle: true });
      expect({ l, promo: chars(x.promo) <= 170 }).toEqual({ l, promo: true });
      expect({ l, description: chars(x.description.join('\n')) <= 4000 }).toEqual({ l, description: true });
      expect({ l, keywords: Buffer.byteLength(x.keywords, 'utf8') <= 100 }).toEqual({ l, keywords: true });
    }
  });
});
