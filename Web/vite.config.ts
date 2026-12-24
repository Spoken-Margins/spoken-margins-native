// Vite builds the web app into `dist/`. `base: './'` keeps every URL relative, so the build works from
// whatever path it is hosted at (where it lives is still the owner's call, #2977).
//
// The service worker is written by hand (`src/app/pwa/service-worker.js`) instead of pulled in from a
// plugin. The small plugin below copies it into the build as `sw.js` and fills in the list of files the
// app shell needs offline, plus a version that changes whenever any of them does.
import { readFileSync, writeFileSync } from 'node:fs';
import { createHash } from 'node:crypto';
import { join } from 'node:path';
import { fileURLToPath } from 'node:url';
import { defineConfig, searchForWorkspaceRoot, type Plugin } from 'vite';
import react from '@vitejs/plugin-react';
import { e2eSilence } from './e2e/silence/silence-plugin.ts';

/** Build files only a listener who turns transcription on needs: the transcription worker and its chunks. */
const OPT_IN_DIR = 'assets/opt-in/';
/**
 * Build files that need the network to do anything, so the offline shell leaves them out and the service worker fetches
 * them as any other request: the landmark scan of a streamed podcast (#6017, src/app/landmark-runtime.ts), and the ink
 * animations a friend opens from the app card (#5802, src/app/screens/AnswerOffer.tsx), podcast search, feed reading and
 * voice lookups (#6248, src/app/online-sources.ts), and the share-link page and the Follow sheet (#6248,
 * src/app/screens/Arrival.tsx and FollowSheet.tsx, loaded through src/app/on-demand.ts, which says "offline" when it can't),
 * the tasters at the end of a friend's item (#6490, src/app/screens/FriendEndTastersOnDemand.tsx), and what only the
 * share-link page and those above import, such as feed and page reading and the listen card's answer panel (#6873).
 */
const ONLINE_DIR = 'assets/online/';
/**
 * The on-demand chunks, by the name the bundler gives them: the entry file's name, or for `apple` the reading code (feeds,
 * pages, Apple's lookup, #6873) that the share-link page and online-sources share. A name that changes lands the chunk in
 * the shell, where e2e/pwa.spec.ts counts it.
 */
const ONLINE_CHUNKS = new Set(['landmark-runtime', 'ink-journeys', 'online-sources', 'Arrival', 'FollowSheet', 'FriendEndTasters', 'apple']);

/**
 * The Margins tab's constants and control labels, from the cases file SessionKit also runs (part of #3216), so the web
 * shows the words SessionKit checks. Only these two parts go into the app, not the cases (logic/margins-control-center.ts).
 */
function marginsControlCenterWords(): string {
  const file = fileURLToPath(new URL('../Contracts/fixtures/margins-control-center/cases.json', import.meta.url));
  const { constants, labels } = JSON.parse(readFileSync(file, 'utf8')) as { constants: unknown; labels: unknown };
  return JSON.stringify({ constants, labels });
}

function serviceWorker(): Plugin {
  const source = fileURLToPath(new URL('./src/app/pwa/service-worker.js', import.meta.url));
  return {
    name: 'spoken-margins-service-worker',
    apply: 'build',
    generateBundle(_options, bundle) {
      // A shell file that imports an online one outright would not start offline: fail the build instead.
      for (const chunk of Object.values(bundle)) {
        if (chunk.type !== 'chunk' || chunk.fileName.startsWith(ONLINE_DIR)) continue;
        const online = chunk.imports.find((name) => name.startsWith(ONLINE_DIR));
        if (online) this.error(`${chunk.fileName} is in the offline shell and imports ${online}, which is not.`);
      }
      // The speech engine (onnxruntime-web, about 27 MB) stays out of the shell: only a listener who turns
      // transcription on downloads it, and transformers.js then keeps it with the model (src/transcribe/).
      const files = Object.keys(bundle).filter((name) => !name.endsWith('.map') && !/(^|\/)ort-wasm[^/]*$/.test(name));
      // The transcription worker (about 546 KB) is opt-in too (#2977): the service worker keeps it only once a
      // listener who turned transcription on has loaded it, so it still works offline after that.
      const optIn = files.filter((name) => name.startsWith(OPT_IN_DIR));
      const shellFiles = files.filter((name) => !name.startsWith(OPT_IN_DIR) && !name.startsWith(ONLINE_DIR));
      // icon-512 (5 KB) is fetched when online: offline, the player's lock-screen artwork uses icon-192 instead (#6873).
      const shell = ['./', ...shellFiles.map((name) => `./${name}`), './manifest.webmanifest', './icons/icon.svg', './icons/icon-192.png'];
      const version = createHash('sha256').update(files.sort().join('\n')).digest('hex').slice(0, 12);
      const code = readFileSync(source, 'utf8')
        .replace('__SM_SHELL__', JSON.stringify(shell))
        .replace('__SM_OPT_IN__', JSON.stringify(optIn.map((name) => `./${name}`)))
        .replace('__SM_VERSION__', JSON.stringify(version));
      this.emitFile({ type: 'asset', fileName: 'sw.js', source: code });
    },
    // public/ is copied as written; the manifest is part of the shell, so it ships without its spaces.
    writeBundle({ dir }) {
      const manifest = join(dir as string, 'manifest.webmanifest');
      writeFileSync(manifest, JSON.stringify(JSON.parse(readFileSync(manifest, 'utf8'))));
    },
  };
}

/** The Content-Security-Policy headers the Playwright web servers send (Web/e2e/csp.ts), or none. */
function e2eCsp(): Record<string, string> | undefined {
  const { SM_E2E_CSP: enforce, SM_E2E_CSP_REPORT_ONLY: reportOnly } = process.env;
  if (!enforce) return undefined;
  return { 'Content-Security-Policy': enforce, ...(reportOnly ? { 'Content-Security-Policy-Report-Only': reportOnly } : {}) };
}

export default defineConfig({
  base: './',
  // e2eSilence() adds nothing unless VITE_E2E_SILENT=1, which only the Playwright web servers set (#3375).
  plugins: [react(), serviceWorker(), e2eSilence()],
  define: { __MARGINS_CONTROL_CENTER_WORDS__: marginsControlCenterWords() },
  build: {
    target: 'es2022',
    sourcemap: false,
    // Vite's stand-in for browsers without modulepreload stays out of the shell: one without it loads the same, unhinted.
    modulePreload: { polyfill: false },
    rolldownOptions: {
      output: {
        // The ink animations behind "See what it does" (#5802) load when a friend opens them, so they stay out of the shell too.
        chunkFileNames: (chunk) => (ONLINE_CHUNKS.has(chunk.name) ? `${ONLINE_DIR}[name]-[hash].js` : 'assets/[name]-[hash].js'),
        // An on-demand chunk's own stylesheet goes with it (the tasters' look, #6490), so it stays out of the shell too.
        assetFileNames: (asset) =>
          asset.names.some((name) => name.endsWith('.css') && ONLINE_CHUNKS.has(name.slice(0, -4)))
            ? `${ONLINE_DIR}[name]-[hash][extname]`
            : 'assets/[name]-[hash][extname]',
      },
    },
  },
  // The transcription worker (src/transcribe/worker.ts) loads transformers.js, which splits into chunks. They are
  // written under OPT_IN_DIR, so the service worker leaves them out of the shell everyone downloads.
  worker: {
    format: 'es',
    rolldownOptions: { output: { entryFileNames: `${OPT_IN_DIR}[name]-[hash].js`, chunkFileNames: `${OPT_IN_DIR}[name]-[hash].js` } },
  },
  // The Playwright web servers set SM_E2E_CSP to the web host's Content-Security-Policy (Web/e2e/csp.ts, #6272), so every
  // journey runs under it. Unset, as in a deploy build, preview sends none.
  preview: { port: 4173, strictPort: true, headers: e2eCsp() },
  // The friend's "See what it does" (#5802) plays the owner-approved ink animations as they are, imported `?raw` from
  // Design/ink-journeys/, which sits outside this folder: the dev server may serve that one folder too.
  server: { fs: { allow: [searchForWorkspaceRoot(process.cwd()), fileURLToPath(new URL('../Design/ink-journeys/', import.meta.url))] } },
});
