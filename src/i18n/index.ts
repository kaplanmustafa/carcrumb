/**
 * Tiny typed i18n layer (no i18next). The language follows the device: the first preferred
 * language CarCrumb supports wins (the same rule iOS uses for the app's own localizations, so
 * system dialogs and our screens agree); anything else falls back to English.
 *
 * - `t(key, params)` looks the key up in the active dictionary; `{name}` placeholders are
 *   filled from `params`, plural entries pick a form on `params.count` (pluralCategory: Hermes
 *   on iOS has no Intl.PluralRules).
 * - `locale` is resolved once at startup. `formatLocale()` is the BCP 47 tag for Intl date and
 *   number formatting (the device's own tag when it maps to the active language, so en-GB
 *   keeps day-month order; see formatTagFor for Arabic and Saudi regions). `uses24HourClock()`
 *   is the device's 12/24-hour setting.
 * - Tests force a language with `setLocale` (src/__testutils__/i18nSetup.ts forces 'tr').
 */
import { getCalendars, getLocales } from 'expo-localization';

import { ar } from './ar';
import { de } from './de';
import { en } from './en';
import { es } from './es';
import { fr } from './fr';
import { it } from './it';
import { ja } from './ja';
import { pluralCategory } from './plural';
import { ptBR } from './pt-BR';
import { tr } from './tr';
import type { Dictionary, Entry, Params, TKey } from './types';
import { zhHans } from './zh-Hans';

export type { TKey, Params } from './types';

export const LOCALES = ['tr', 'en', 'de', 'fr', 'es', 'it', 'pt-BR', 'ar', 'ja', 'zh-Hans'] as const;
export type AppLocale = (typeof LOCALES)[number];

export const FALLBACK_LOCALE: AppLocale = 'en';

export const dictionaries: Record<AppLocale, Dictionary> = {
  tr,
  en,
  de,
  fr,
  es,
  it,
  'pt-BR': ptBR,
  ar,
  ja,
  'zh-Hans': zhHans,
};

/**
 * One BCP 47 tag → supported locale, or null. pt-* → pt-BR; zh-Hans* / zh-CN / zh-SG / zh-MY →
 * zh-Hans; Traditional Chinese (zh-Hant, zh-TW, zh-HK, zh-MO) is not supported.
 */
export function matchLocale(tag: string): AppLocale | null {
  const parts = tag.replace(/_/g, '-').split('-');
  const language = (parts[0] ?? '').toLowerCase();
  const rest = parts.slice(1);
  const script = rest.find((p) => p.length === 4)?.toLowerCase();
  const region = rest.find((p) => p.length === 2 || /^\d{3}$/.test(p))?.toUpperCase();
  switch (language) {
    case 'pt':
      return 'pt-BR';
    case 'zh':
      if (script === 'hans') return 'zh-Hans';
      if (script === 'hant') return null;
      return region === undefined || region === 'CN' || region === 'SG' || region === 'MY' ? 'zh-Hans' : null;
    default:
      return (LOCALES as readonly string[]).includes(language) ? (language as AppLocale) : null;
  }
}

/** Preferred device languages (most preferred first) → the locale and the tag to format with. */
export function resolveLocale(tags: readonly string[]): { locale: AppLocale; formatTag: string } {
  for (const tag of tags) {
    const match = matchLocale(tag);
    if (match) return { locale: match, formatTag: formatTagFor(match, tag) };
  }
  return { locale: FALLBACK_LOCALE, formatTag: FALLBACK_LOCALE };
}

/**
 * Tag for Intl formatting. Saudi regions default to the Umm al-Qura calendar on Apple platforms,
 * and Hermes cannot be given `calendar: 'gregory'` (it passes the id to NSCalendar, whose name is
 * "gregorian"). So: any Arabic → ar-AE (Gregorian calendar, Latin digits, like our own strings);
 * any other *-SA → the bare language tag.
 */
export function formatTagFor(match: AppLocale, tag: string): string {
  if (match === 'ar') return 'ar-AE';
  const parts = tag.replace(/_/g, '-').split('-');
  if (parts.slice(1).some((p) => p.toUpperCase() === 'SA')) return match === 'zh-Hans' || match === 'pt-BR' ? match : parts[0].toLowerCase();
  return parts.join('-');
}

function deviceTags(): string[] {
  try {
    return getLocales().map((l) => l.languageTag);
  } catch {
    return [];
  }
}

function deviceUses24HourClock(): boolean | null {
  try {
    return getCalendars()[0]?.uses24hourClock ?? null;
  } catch {
    return null;
  }
}

const initial = resolveLocale(deviceTags());

/** The app language, resolved once at startup from the device's preferred languages. */
export let locale: AppLocale = initial.locale;
let formatTag = initial.formatTag;
let clock24: boolean | null = deviceUses24HourClock();

/** BCP 47 tag for Intl / toLocale* calls. */
export function formatLocale(): string {
  return formatTag;
}

/** The device's 24-hour setting; null when unknown (the language's default is used). */
export function uses24HourClock(): boolean | null {
  return clock24;
}

/**
 * Test-only: switch the language, optionally the formatting tag (e.g. 'en-GB') and the
 * 12/24-hour setting (null = language default).
 */
export function setLocale(next: AppLocale, nextFormatTag: string = next, nextClock24: boolean | null = null): void {
  locale = next;
  formatTag = nextFormatTag;
  clock24 = nextClock24;
}

/** Fills `{name}` placeholders; unknown placeholders are left as they are. */
export function interpolate(text: string, params?: Params): string {
  if (!params) return text;
  return text.replace(/\{(\w+)\}/g, (whole, name: string) => (name in params ? String(params[name]) : whole));
}

/** The translated string for `key` in the active language. */
export function t(key: TKey, params?: Params): string {
  const entry: Entry = dictionaries[locale][key] ?? tr[key];
  const text = typeof entry === 'string' ? entry : (entry[pluralCategory(locale, Number(params?.count ?? 0))] ?? entry.other);
  return interpolate(text, params);
}

/**
 * A record whose values are rebuilt from the dictionary on every read, so module-level
 * tables (state titles, error texts, …) follow `setLocale` in tests. Keys stay enumerable,
 * so Object.keys / values / entries work as on a plain object.
 */
export function localized<K extends string, V>(keys: readonly K[], build: (key: K) => V): Record<K, V> {
  const record = {} as Record<K, V>;
  for (const key of keys) Object.defineProperty(record, key, { enumerable: true, get: () => build(key) });
  return record;
}
