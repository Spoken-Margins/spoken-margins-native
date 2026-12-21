// The production-build half of the #3375 guard (#6542): `vite build` the way the deploy runs it
// (research/B4/deploy/deploy-web.sh: `npm run build -- --outDir ... --emptyOutDir`, without VITE_E2E_SILENT) must carry
// none of the test-only silence code. It needs Web/node_modules, which only the hosted web job installs, so the
// Playwright suite there runs it (e2e/silence.spec.ts, one project); Web/src/e2e-guard/silence-guard.test.ts runs it
// too where Web/node_modules exists (a Mac fast run, a worktree) and says it skipped otherwise.
import { execFileSync } from 'node:child_process';
import { existsSync, mkdtempSync, readFileSync, readdirSync, rmSync, statSync } from 'node:fs';
import { tmpdir } from 'node:os';
import { join, relative } from 'node:path';
import { fileURLToPath } from 'node:url';
import { SILENT_ENV, SILENT_TAG_ID } from './silence-plugin.ts';

/** The Web/ folder. */
export const webRoot = fileURLToPath(new URL('../../', import.meta.url));

/** Where `vite` is when Web/node_modules is installed. */
export const viteBin = (web: string = webRoot): string => join(web, 'node_modules/.bin/vite');

/** Whether this checkout can build the app (Web/node_modules installed). */
export const canBuild = (web: string = webRoot): boolean => existsSync(viteBin(web));

/** What marks the test-only silence code in a built file: the script's global and its tag's id. */
export const SILENCE_MARK = new RegExp(`__smSilent|${SILENT_TAG_ID}`);

function files(dir: string, found: string[] = []): string[] {
  for (const name of readdirSync(dir)) {
    const path = join(dir, name);
    if (statSync(path).isDirectory()) files(path, found);
    else found.push(path);
  }
  return found;
}

/** The built HTML and script files under `out` (relative paths) that carry the silence code. */
export function silenceLeaks(out: string): string[] {
  const built = files(out).filter((path) => /\.(html|js|mjs)$/.test(path));
  if (!built.some((path) => path.endsWith('index.html'))) throw new Error(`no index.html in the build at ${out}`);
  return built.filter((path) => SILENCE_MARK.test(readFileSync(path, 'utf8'))).map((path) => relative(out, path));
}

/**
 * Builds the app as the deploy does, into a temporary folder, and returns the built files that carry the silence code
 * (none is right). `env` adds to or overrides the build's environment; the variable that turns the silence code on is
 * removed first, so only an `env` that sets it again (as the guard's own check of itself does) puts it back.
 */
export function productionBuildLeaks(env: Record<string, string> = {}, web: string = webRoot): string[] {
  const out = mkdtempSync(join(tmpdir(), 'sm-web-prod-'));
  try {
    const buildEnv: NodeJS.ProcessEnv = { ...process.env, VITE_RELAY_ORIGIN: 'https://relay.test' };
    delete buildEnv[SILENT_ENV];
    Object.assign(buildEnv, env);
    execFileSync(viteBin(web), ['build', '--outDir', out, '--emptyOutDir', '--logLevel', 'warn'], { cwd: web, env: buildEnv, stdio: 'pipe' });
    return silenceLeaks(out);
  } finally {
    rmSync(out, { recursive: true, force: true });
  }
}
