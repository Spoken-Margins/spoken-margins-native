// Playwright builds the app into `dist-e2e/` and serves it through `vite preview` (see webServer), in Chromium at a
// phone size (390×844) and a laptop size (1280×800), and the `phone-*` specs at iPhone size in Chrome and WebKit.
// Screenshots go to `artifacts/web-2982/` at the repo root, which git ignores.
// Nothing here may reach the Mac's speakers (#3375): `--mute-audio` on every Chromium-family project, and the web servers
// build with VITE_E2E_SILENT=1, which injects e2e/silence/silence-script.js (WebKit refuses `--mute-audio`).
import { fileURLToPath } from 'node:url';
import { defineConfig, devices, type Project } from '@playwright/test';
import { testPolicies } from './csp.ts';

// Threads run side by side on one Mac, so another worktree may hold the port: set SM_E2E_PORT to move.
const port = Number(process.env.SM_E2E_PORT ?? 4173);
// Both web servers send the web host's Content-Security-Policy (#6272), reporting violations to the link stub server.
const csp = testPolicies('http://127.0.0.1:4174');

// Where hosted-web runs each test (#6840). Hosted Macs are often never assigned, so CI runs on Linux everything that
// gives the same result there, and on a Mac only the rest. SM_E2E_SIDE is `linux`, `mac` or unset (everything, as
// authors run it). On the Mac: the whole of `phone-webkit`, the stand-in for Safari on an iPhone, since WebKit on Linux
// plays and speaks through other code; the whole of `chrome-transcribe`, and any test tagged `@mac`, because they record
// a voice Margin, which Chrome and Chromium on Linux cannot (no AAC encoder). e2e/sides-check.ts fails CI if the two
// sides together are not exactly the whole suite.
const side = process.env.SM_E2E_SIDE;
if (side && side !== 'linux' && side !== 'mac') throw new Error(`SM_E2E_SIDE is "${side}"; it is linux, mac or unset.`);
const MAC_PROJECTS = ['phone-webkit', 'chrome-transcribe'];
function onThisSide(projects: Project[]): Project[] {
  if (!side) return projects;
  return projects.flatMap((project) => {
    if (MAC_PROJECTS.includes(project.name!)) return side === 'mac' ? [project] : [];
    return [{ ...project, ...(side === 'mac' ? { grep: /@mac/ } : { grepInvert: /@mac/ }) }];
  });
}

export default defineConfig({
  testDir: '.',
  // Empties the CSP violation log, and fails the run if a page reported one (e2e/csp.ts).
  globalSetup: './csp-setup.ts',
  outputDir: '../../artifacts/web-e2e/test-results',
  fullyParallel: false,
  workers: 1,
  retries: 0,
  reporter: [['list']],
  timeout: 45_000,
  use: {
    baseURL: `http://127.0.0.1:${port}/`,
    serviceWorkers: 'block',
    trace: 'retain-on-failure',
    launchOptions: {
      // A fake microphone, so the voice Margin test records without a prompt or a device.
      args: ['--use-fake-ui-for-media-stream', '--use-fake-device-for-media-stream', '--mute-audio'],
    },
  },
  projects: onThisSide([
    {
      name: 'phone',
      testIgnore: /phone-[\w-]+\.spec\.ts$/,
      use: { ...devices['Desktop Chrome'], viewport: { width: 390, height: 844 }, hasTouch: true, isMobile: false },
    },
    {
      name: 'laptop',
      testIgnore: /phone-[\w-]+\.spec\.ts$/,
      use: { ...devices['Desktop Chrome'], viewport: { width: 1280, height: 800 } },
    },
    {
      // The owner's phone feedback (#2977) is checked at iPhone size in installed Google Chrome and in WebKit, the
      // engine under Safari on an iPhone: specs named `phone-*.spec.ts`.
      name: 'phone-chrome',
      testMatch: /(phone-[\w-]+|silence)\.spec\.ts$/,
      use: { ...devices['Desktop Chrome'], channel: 'chrome', viewport: { width: 393, height: 659 }, hasTouch: true },
    },
    {
      name: 'phone-webkit',
      testMatch: /(phone-[\w-]+|silence)\.spec\.ts$/,
      // WebKit takes none of Chrome's fake-microphone switches; it brings its own mock microphone.
      use: { ...devices['iPhone 15 Pro'], launchOptions: { args: [] } },
    },
    {
      // On-device transcription (transcribe.spec.ts) in installed Google Chrome, the browser listeners use, rather
      // than the bundled Chromium. The fake microphone plays a spoken clip once (`%noloop`).
      name: 'chrome-transcribe',
      testMatch: /(transcribe|silence)\.spec\.ts$/,
      timeout: 180_000,
      use: {
        ...devices['Desktop Chrome'],
        channel: 'chrome',
        viewport: { width: 390, height: 844 },
        hasTouch: true,
        launchOptions: {
          args: [
            '--use-fake-ui-for-media-stream',
            '--use-fake-device-for-media-stream',
            '--mute-audio',
            `--use-file-for-fake-audio-capture=${fileURLToPath(new URL('./audio/ask-not-16k.wav', import.meta.url))}%noloop`,
          ],
        },
      },
    },
  ]),
  webServer: [
    {
      // Its own build in `dist-e2e/` (git-ignored, never deployed), with a relay origin only the tests' routes
      // answer, so the consent journey can count relay calls.
      command: `npx vite build --outDir dist-e2e --emptyOutDir --logLevel warn && npx vite preview --outDir dist-e2e --host 127.0.0.1 --port ${port} --strictPort`,
      env: { VITE_RELAY_ORIGIN: 'https://relay.test', SM_E2E_CSP: csp.enforce, SM_E2E_CSP_REPORT_ONLY: csp.reportOnly, VITE_E2E_SILENT: '1' },
      cwd: '..',
      url: `http://127.0.0.1:${port}/`,
      reuseExistingServer: false,
      timeout: 120_000,
    },
    {
      // The link-opening journeys: the same build as above, into the git-ignored `dist-link-stub/` (never deployed),
      // served with a stub link server on 4174 that only serves links, as the web app can only open them (#3542).
      command:
        'npx vite build --outDir dist-link-stub --emptyOutDir --logLevel warn && node e2e/link-stub-server.ts',
      env: { VITE_RELAY_ORIGIN: 'http://127.0.0.1:4174', SM_E2E_CSP: csp.enforce, SM_E2E_CSP_REPORT_ONLY: csp.reportOnly, VITE_E2E_SILENT: '1' },
      cwd: '..',
      url: 'http://127.0.0.1:4174/',
      reuseExistingServer: false,
      timeout: 120_000,
    },
  ],
});
