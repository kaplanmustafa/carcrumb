/**
 * Localization guard: user-visible text lives in src/i18n (tr.ts is the source). A Turkish-only
 * letter (ç ğ ı İ ö ş ü …) in app code outside comments means a string was not extracted.
 * Identifiers are English, so any such letter in code is a string literal or JSX text.
 * Product names and numbers without Turkish letters ("CarPlay", "14:32") are allowed.
 */
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative, sep } from 'node:path';

const ROOT = join(__dirname, '..', '..', '..');
const SKIP_DIRS = new Set(['__tests__', '__testutils__', 'i18n']);
const TURKISH = /[çğıİöşüÇĞÖŞÜ]/;

function sourceFiles(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return SKIP_DIRS.has(name) ? [] : sourceFiles(path);
    return /\.(ts|tsx)$/.test(name) && !/\.d\.ts$/.test(name) ? [path] : [];
  });
}

/** Removes block comments and `//` line comments (not `://` inside URLs). Keeps line numbers. */
export function stripComments(text: string): string {
  return text
    .replace(/\/\*[\s\S]*?\*\//g, (c) => c.replace(/[^\n]/g, ' '))
    .replace(/(^|[^:'"`\\])\/\/.*$/gm, '$1');
}

export function turkishLines(text: string): number[] {
  return stripComments(text)
    .split(/\r?\n/)
    .flatMap((line, i) => (TURKISH.test(line) ? [i + 1] : []));
}

const files = [join(ROOT, 'App.tsx'), ...sourceFiles(join(ROOT, 'src'))];
const rel = (f: string) => relative(ROOT, f).split(sep).join('/');

describe('no hard-coded Turkish in app code', () => {
  it('scans App.tsx, screens, features and design components', () => {
    const names = files.map(rel);
    expect(names).toContain('App.tsx');
    expect(names).toContain('src/features/home/HomeScreen.tsx');
    expect(names).toContain('src/design/components.tsx');
    expect(names.some((n) => n.startsWith('src/i18n/'))).toBe(false);
  });

  it.each(files.map((f) => [rel(f), f]))('%s', (_name, file) => {
    expect(turkishLines(readFileSync(file, 'utf8'))).toEqual([]);
  });

  it('rule flags strings and JSX text, ignores comments and URLs', () => {
    expect(turkishLines(`const a = 'Yükleniyor…';`)).toEqual([1]);
    expect(turkishLines(`<Txt>\n  Henüz park kaydı yok.\n</Txt>`)).toEqual([2]);
    expect(turkishLines(`label={\`\${n} yolculuğu böl\`}`)).toEqual([1]);
    expect(turkishLines(`// Türkçe yorum`)).toEqual([]);
    expect(turkishLines(`/** Çok satırlı\n * yorum ı */\nconst x = 1;`)).toEqual([]);
    expect(turkishLines(`const u = 'maps://x'; // Kaydet`)).toEqual([]);
  });
});
