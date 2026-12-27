/**
 * pluralCategory replaces Intl.PluralRules, which Hermes on iOS does not have. Node's
 * Intl.PluralRules (full ICU) is the reference here.
 */
import { LOCALES, setLocale, t } from '..';
import { pluralCategory } from '../plural';

describe('pluralCategory matches CLDR (Node Intl.PluralRules)', () => {
  const counts = [...Array.from({ length: 201 }, (_, i) => i), 1_000, 1_001, 100_000, 1_000_000, 2_000_000];
  it.each(LOCALES)('%s for 0–200 and large counts', (l) => {
    const reference = new Intl.PluralRules(l);
    for (const n of counts) expect({ n, c: pluralCategory(l, n) }).toEqual({ n, c: reference.select(n) });
  });
});

describe('t() without Intl.PluralRules (as on Hermes iOS)', () => {
  const original = Intl.PluralRules;
  beforeAll(() => {
    // @ts-expect-error simulating Hermes on iOS, where the constructor does not exist
    delete Intl.PluralRules;
  });
  afterAll(() => {
    Object.defineProperty(Intl, 'PluralRules', { value: original, writable: true, configurable: true });
    setLocale('tr', 'tr-TR');
  });

  it('still picks plural forms in every language', () => {
    expect(typeof (Intl as { PluralRules?: unknown }).PluralRules).toBe('undefined');
    for (const l of LOCALES) {
      setLocale(l);
      for (const count of [0, 1, 2, 3, 11, 100]) {
        const text = t('home.car.body', { count, name: 'X' });
        expect(text).toContain('X');
        expect(text).not.toMatch(/[{}]/);
      }
    }
    setLocale('en');
    expect(t('home.car.body', { count: 1, name: 'X' })).toContain('1 trip.');
    setLocale('ar');
    expect(t('home.car.body', { count: 2, name: 'X' })).toContain('رحلتين');
  });
});
