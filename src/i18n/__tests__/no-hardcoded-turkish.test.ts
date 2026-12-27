/**
 * Localization guard: user-visible text lives in src/i18n (tr.ts is the source). Structural,
 * with the TypeScript parser: JSX text, string literals given to UI props (label, title,
 * footer, …) and any string containing a Turkish letter are reported, unless allowlisted.
 * Comments are not part of the syntax tree, so they never count.
 */
import { readdirSync, readFileSync, statSync } from 'node:fs';
import { join, relative, sep } from 'node:path';
import ts from 'typescript';

const ROOT = join(__dirname, '..', '..', '..');
const SKIP_DIRS = new Set(['__tests__', '__testutils__', 'i18n']);
const TURKISH = /[çğıİöşüÇĞÖŞÜ]/;
/** Props whose string values are shown to the user. */
const UI_PROPS = /^(label|title|footer|value|placeholder|description|message|note|hint|explanation|subtitle|text|confirmLabel|confirmTitle|confirmMessage|cancelLabel)$/;
/** Same in every language: product and port names, symbols. */
const ALLOWED = new Set(['CarCrumb', 'CarPlay', 'Bluetooth', 'Bluetooth LE', 'USB', 'AirPlay', 'HDMI', '—', '–', '·']);

function sourceFiles(dir: string): string[] {
  return readdirSync(dir).flatMap((name) => {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) return SKIP_DIRS.has(name) ? [] : sourceFiles(path);
    return /\.(ts|tsx)$/.test(name) && !/\.d\.ts$/.test(name) ? [path] : [];
  });
}

/** Text with letters that is not allowlisted counts as copy. */
const isCopy = (s: string) => /\p{L}/u.test(s) && !ALLOWED.has(s.trim());

/** The prop or object key a string literal is the direct value of, if any. */
function propName(node: ts.Node): string | undefined {
  let p = node.parent;
  if (p && ts.isJsxExpression(p)) p = p.parent;
  if (p && ts.isJsxAttribute(p)) return p.name.getText();
  if (p && ts.isPropertyAssignment(p) && p.initializer === node) return p.name.getText().replace(/['"]/g, '');
  return undefined;
}

/** Hard-coded copy found in a source text: "line: text". */
export function hardCodedCopy(text: string, fileName = 'x.tsx'): string[] {
  const source = ts.createSourceFile(fileName, text, ts.ScriptTarget.Latest, true, ts.ScriptKind.TSX);
  const found: string[] = [];
  const report = (node: ts.Node, s: string) => found.push(`${source.getLineAndCharacterOfPosition(node.getStart()).line + 1}: ${s.trim()}`);
  const visit = (node: ts.Node) => {
    if (ts.isJsxText(node)) {
      if (isCopy(node.text)) report(node, node.text);
    } else if (ts.isStringLiteral(node) || ts.isNoSubstitutionTemplateLiteral(node)) {
      const s = node.text;
      const prop = propName(node);
      if (TURKISH.test(s) || (prop !== undefined && UI_PROPS.test(prop) && isCopy(s))) report(node, s);
    } else if (ts.isTemplateExpression(node)) {
      const parts = [node.head.text, ...node.templateSpans.map((x) => x.literal.text)].join(' ');
      const prop = propName(node);
      if (TURKISH.test(parts) || (prop !== undefined && UI_PROPS.test(prop) && isCopy(parts))) report(node, parts);
    }
    ts.forEachChild(node, visit);
  };
  visit(source);
  return found;
}

const files = [join(ROOT, 'App.tsx'), ...sourceFiles(join(ROOT, 'src'))];
const rel = (f: string) => relative(ROOT, f).split(sep).join('/');

describe('no hard-coded copy in app code', () => {
  it('scans App.tsx, screens, features and design components', () => {
    const names = files.map(rel);
    expect(names).toContain('App.tsx');
    expect(names).toContain('src/features/home/HomeScreen.tsx');
    expect(names).toContain('src/design/components.tsx');
    expect(names.some((n) => n.startsWith('src/i18n/'))).toBe(false);
  });

  it.each(files.map((f) => [rel(f), f]))('%s', (_name, file) => {
    expect(hardCodedCopy(readFileSync(file, 'utf8'), file)).toEqual([]);
  });

  it('rule flags JSX text, UI props and Turkish strings; ignores comments, keys and allowlisted names', () => {
    expect(hardCodedCopy(`const a = 'Yükleniyor…';`)).toEqual(['1: Yükleniyor…']);
    expect(hardCodedCopy(`<Txt>\n  No parking yet.\n</Txt>`)).toEqual(['2: No parking yet.']);
    expect(hardCodedCopy(`<Section title="Settings" />`)).toEqual(['1: Settings']);
    expect(hardCodedCopy(`<Row label={'Save'} />`)).toEqual(['1: Save']);
    expect(hardCodedCopy(`const c = { footer: 'Kept on device' };`)).toEqual(['1: Kept on device']);
    expect(hardCodedCopy(`const l = <Row label={\`\${n} trips\`} />;`)).toEqual(['1: trips']);
    expect(hardCodedCopy(`// Türkçe yorum\n/** Çok satırlı\n * yorum ı */\nconst x = 1;`)).toEqual([]);
    expect(hardCodedCopy(`<Row label="CarPlay" value="—" tone="secondary" />`)).toEqual([]);
    expect(hardCodedCopy(`<Row label={t('trip.start')} value={time} />`)).toEqual([]);
    expect(hardCodedCopy(`const u = 'maps://x'; const k = { kind: 'auto' };`)).toEqual([]);
  });
});
