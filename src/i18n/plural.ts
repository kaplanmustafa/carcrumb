/**
 * CLDR cardinal plural rules for our ten languages, as a pure function. Hermes on iOS has no
 * Intl.PluralRules (only Collator, DateTimeFormat, NumberFormat), so t() must not use it.
 * Tested against Node's Intl.PluralRules (src/i18n/__tests__/plural.test.ts).
 */
import type { PluralCategory } from './types';

/** Locales whose plural rules this file knows (the app locales). */
export type PluralLocale = 'tr' | 'en' | 'de' | 'fr' | 'es' | 'it' | 'pt-BR' | 'ar' | 'ja' | 'zh-Hans';

/** Plural category of `n` (a count: counts are non-negative integers) in `locale`. */
export function pluralCategory(locale: PluralLocale, n: number): PluralCategory {
  const count = Math.abs(n);
  if (!Number.isInteger(count)) return 'other';
  // es, fr, it, pt: "many" for whole millions (1 000 000 trips is theoretical, but cheap).
  const million = count !== 0 && count % 1_000_000 === 0;
  switch (locale) {
    case 'ja':
    case 'zh-Hans':
      return 'other';
    case 'fr':
    case 'pt-BR':
      if (count === 0 || count === 1) return 'one';
      return million ? 'many' : 'other';
    case 'es':
    case 'it':
      if (count === 1) return 'one';
      return million ? 'many' : 'other';
    case 'ar': {
      if (count === 0) return 'zero';
      if (count === 1) return 'one';
      if (count === 2) return 'two';
      const mod100 = count % 100;
      if (mod100 >= 3 && mod100 <= 10) return 'few';
      if (mod100 >= 11 && mod100 <= 99) return 'many';
      return 'other';
    }
    default:
      // tr, en, de
      return count === 1 ? 'one' : 'other';
  }
}
