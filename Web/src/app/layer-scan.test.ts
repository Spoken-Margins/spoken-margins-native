// Every web layer gives focus back when it closes (#6582, WCAG 2.4.3). "See what it does" was a hand-made
// `div role="dialog"` that forgot to, so closing it left a keyboard or screen-reader user on the page body. A layer drawn
// over a screen goes through Layer.tsx, which restores focus, keeps Tab inside, closes on Escape and carries a name; a
// native <dialog> calls useRestoreFocus. This fails for a new dialog that does neither.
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
    return entry.name.endsWith('.tsx') ? [path] : [];
  });
}

const DIALOG_ROLE = /role=\{?\s*["'`](alert)?dialog["'`]/g;
const NATIVE_DIALOG = /<dialog\b/g;
const RESTORE = /useRestoreFocus\(/g;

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
  const natives = count(text, NATIVE_DIALOG);
  if (natives > count(text, RESTORE)) problems.push(`${path}: ${natives} <dialog>, fewer useRestoreFocus calls; each one gives focus back when it closes`);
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
  assert.deepEqual(layerProblems('screens/New.tsx', "useRestoreFocus('#x');\n<dialog ref={d}>"), []);
  assert.deepEqual(layerProblems('screens/New.tsx', '<Layer className="x" label="Y" onClose={close}>'), []);
  assert.equal(layerProblems('screens/NowPlaying.tsx', '<div role="dialog"></div><div role="dialog"></div>').length, 1);
});
