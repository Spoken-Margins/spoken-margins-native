// Every web layer gives focus back when it closes (#6582, WCAG 2.4.3). "See what it does" was a hand-made
// `div role="dialog"` that forgot to, so closing it left a keyboard or screen-reader user on the page body. A layer drawn
// over a screen goes through Layer.tsx, which restores focus, keeps Tab inside, closes on Escape and carries a name; a
// native <dialog> calls useRestoreFocus in the same component. This fails for a new dialog that does neither.
//
// What it can't see: a role or element name built at run time (`role={kind}`, `createElement(tag)`), one passed in
// spread props (`{...dialogProps}`), and a component that calls useRestoreFocus but in a branch that doesn't run. It
// splits a file into components at top-level `function` and `const X = (`/`function`/`memo(`/`forwardRef(` lines, so a
// dialog inside a nested helper counts against the component it sits in.
import assert from 'node:assert/strict';
import { readFileSync, readdirSync } from 'node:fs';
import { join, relative } from 'node:path';
import { test } from 'node:test';
import { fileURLToPath } from 'node:url';

const app = fileURLToPath(new URL('./', import.meta.url));

function sources(dir: string): string[] {
  return readdirSync(dir, { withFileTypes: true }).flatMap((entry) => {
    const path = join(dir, entry.name);
    if (entry.isDirectory()) return sources(path);
    return /\.(ts|tsx)$/.test(entry.name) && !/\.test\.ts$/.test(entry.name) ? [path] : [];
  });
}

// JSX `role="dialog"` or `role={'dialog'}`, and DOM `setAttribute('role', 'dialog')` or `.role = 'dialog'` in .ts.
const DIALOG_ROLE = /role=\{?\s*["'`](alert)?dialog["'`]|setAttribute\(\s*["'`]role["'`]\s*,\s*["'`](alert)?dialog["'`]|\.role\s*=\s*["'`](alert)?dialog["'`]/g;
// JSX `<dialog` and DOM `createElement('dialog')`.
const NATIVE_DIALOG = /<dialog\b|createElement\(\s*["'`]dialog["'`]/g;
const RESTORE = /useRestoreFocus\(/;
// A framed page hears its own keys, so its HTML goes through closingOnEscape or Escape inside it does nothing.
const DEAF_FRAME = /srcDoc=\{(?!\s*closingOnEscape\()|srcDoc=["']/g;
/** Where a top-level component or helper starts. */
const COMPONENT_START = /\n(?=(?:export\s+)?(?:default\s+)?(?:async\s+)?function\s|(?:export\s+)?const\s+\w+\s*(?::[^=]+)?=\s*(?:\(|async\s|function|memo\(|forwardRef\())/;

/**
 * Hand-made dialogs that stay, with the most each file may hold. The share-link screens are the page a link opens to,
 * with nothing under them to go back to. Now Playing restores focus itself (useRestoreFocus('.mini-open')) and is being
 * rewritten in #6560, so it moves to Layer after that lands.
 */
const ALLOWED: Record<string, number> = {
  'screens/Arrival.tsx': 4,
  'screens/ArrivalOnDemand.tsx': 2,
  'screens/ArrivalListen.tsx': 1,
  'screens/NowPlaying.tsx': 1,
};

const count = (text: string, pattern: RegExp) => text.match(pattern)?.length ?? 0;

/** What is wrong with one file: a hand-made dialog role outside Layer.tsx, or a <dialog> with no focus restore. */
export function layerProblems(path: string, text: string): string[] {
  const problems: string[] = [];
  const roles = count(text, DIALOG_ROLE);
  if (path !== 'Layer.tsx' && roles > (ALLOWED[path] ?? 0)) problems.push(`${path}: draws role="dialog" ${roles} time(s); draw the layer with <Layer> (src/app/Layer.tsx)`);
  if (count(text, DEAF_FRAME) > 0) problems.push(`${path}: a frame's srcDoc doesn't go through closingOnEscape (src/app/frame-escape.ts)`);
  // Each component that draws a native <dialog> gives focus back itself.
  for (const component of text.split(COMPONENT_START)) {
    if (count(component, NATIVE_DIALOG) > 0 && !RESTORE.test(component)) {
      const name = component.match(/(?:function|const)\s+(\w+)/)?.[1] ?? '(top of file)';
      problems.push(`${path}: ${name} draws a <dialog> and doesn't call useRestoreFocus`);
    }
  }
  return problems;
}

test('every web dialog is drawn through Layer, or is a <dialog> that restores focus', () => {
  const files = sources(app);
  assert.ok(files.length > 20, 'the walk found the web sources');
  const problems = files.flatMap((path) => layerProblems(relative(app, path), readFileSync(path, 'utf8')));
  assert.deepEqual(problems, []);
});

test('the scan catches each way a layer could forget', () => {
  assert.equal(layerProblems('screens/New.tsx', '<div className="x" role="dialog" aria-modal="true">').length, 1);
  assert.equal(layerProblems('screens/New.tsx', "<div role={'alertdialog'}>").length, 1);
  assert.equal(layerProblems('screens/New.tsx', '<dialog ref={d} className="sheet">').length, 1);
  assert.deepEqual(layerProblems('screens/New.tsx', "function A() {\n  useRestoreFocus('#x');\n  return <dialog ref={d}>;\n}"), []);
  // One component restoring focus doesn't cover another in the same file.
  assert.deepEqual(
    layerProblems('screens/New.tsx', "function A() {\n  useRestoreFocus('#x');\n  return <dialog ref={a}>;\n}\nfunction B() {\n  return <dialog ref={b}>;\n}"),
    ['screens/New.tsx: B draws a <dialog> and doesn\'t call useRestoreFocus'],
  );
  assert.equal(layerProblems('screens/New.tsx', "const Sheet = () => {\n  return <dialog />;\n};").length, 1);
  // The same mistakes made from plain DOM code in a .ts file.
  assert.equal(layerProblems('logic/x.ts', "box.setAttribute('role', 'dialog');").length, 1);
  assert.equal(layerProblems('logic/x.ts', "const d = document.createElement('dialog');").length, 1);
  assert.deepEqual(layerProblems('screens/New.tsx', '<Layer className="x" label="Y" onClose={close}>'), []);
  assert.equal(layerProblems('screens/New.tsx', '<iframe srcDoc={page} />').length, 1);
  assert.deepEqual(layerProblems('screens/New.tsx', '<iframe srcDoc={closingOnEscape(page)} />'), []);
  assert.equal(layerProblems('screens/NowPlaying.tsx', '<div role="dialog"></div><div role="dialog"></div>').length, 1);
});
