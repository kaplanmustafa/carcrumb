import { statePresentation } from '../../features/detection/presentation';
import { formatDistance, formatDuration } from '../../features/trips/format';
import { dictionaries, interpolate, LOCALES, locale, matchLocale, resolveLocale, setLocale, t, type AppLocale } from '..';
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
    expect(d['home.status.footer']).toContain('iPhone');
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

  it('takes the first supported preferred language, else English', () => {
    expect(resolveLocale(['de-DE', 'tr-TR'])).toEqual({ locale: 'de', formatTag: 'de-DE' });
    expect(resolveLocale(['ko-KR', 'tr-TR'])).toEqual({ locale: 'tr', formatTag: 'tr-TR' });
    expect(resolveLocale(['zh-Hant-TW', 'ja-JP'])).toEqual({ locale: 'ja', formatTag: 'ja-JP' });
    expect(resolveLocale(['ko-KR', 'nl-NL'])).toEqual({ locale: 'en', formatTag: 'en' });
    expect(resolveLocale([])).toEqual({ locale: 'en', formatTag: 'en' });
  });
});
