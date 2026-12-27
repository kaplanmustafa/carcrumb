import type { tr } from './tr';

/** CLDR plural categories (CLDR; see plural.ts). `other` is always required. */
export type PluralCategory = 'zero' | 'one' | 'two' | 'few' | 'many' | 'other';

/** A string that depends on `{count}`: one entry per plural category of the language. */
export type PluralForms = { other: string } & Partial<Record<Exclude<PluralCategory, 'other'>, string>>;

export type Entry = string | PluralForms;

/** Every key of the Turkish source dictionary. */
export type TKey = keyof typeof tr;

/**
 * The shape every translation must have: exactly tr's keys (a missing key or an extra key is
 * a tsc error), a plain string where tr has one, plural forms where tr has them.
 */
export type Dictionary = { [K in TKey]: (typeof tr)[K] extends string ? string : PluralForms };

export type Params = Record<string, string | number>;
