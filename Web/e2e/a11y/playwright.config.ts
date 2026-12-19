// The on-demand accessibility scan (#6198): axe-core's WCAG 2.0, 2.1 and 2.2 level A and AA rules over spokenmargins.com
// (Site/), the web listener and a share link's pages, plus a keyboard-only walk of a share link's main path. It is a
// survey, not a gate: it writes what it finds and fails only when a page can't be reached. It never runs in the e2e
// suite or in CI (its files end in `.a11y.ts`), so it costs nothing until someone runs it.
// Run: cd Web && npx playwright test -c e2e/a11y/playwright.config.ts
// Findings go to `artifacts/a11y/` at the repo root (git-ignored), or SM_A11Y_DIR: one JSON per page and summary.md.
import { defineConfig, devices } from '@playwright/test';

const site = Number(process.env.SM_A11Y_SITE_PORT ?? 4175);

export default defineConfig({
  testDir: '.',
  testMatch: /\.a11y\.ts$/,
  outputDir: '../../../artifacts/a11y/test-results',
  fullyParallel: false,
  workers: 1,
  retries: 0,
  reporter: [['list']],
  timeout: 90_000,
  // axe is injected as a script; the pages set no CSP today, but a later one must not hide them from the scan.
  // A share link plays its episode here, so Chromium is muted as in every other config (#3375), and the web build
  // carries the silence script (VITE_E2E_SILENT below).
  use: { serviceWorkers: 'block', bypassCSP: true, launchOptions: { args: ['--mute-audio'] } },
  projects: [
    { name: 'phone', use: { ...devices['Desktop Chrome'], viewport: { width: 390, height: 844 }, hasTouch: true } },
    { name: 'laptop', use: { ...devices['Desktop Chrome'], viewport: { width: 1280, height: 800 } } },
    // The site and the web player both have a dark palette (prefers-color-scheme), with its own contrast.
    { name: 'phone-dark', use: { ...devices['Desktop Chrome'], viewport: { width: 390, height: 844 }, hasTouch: true, colorScheme: 'dark' } },
  ],
  webServer: [
    {
      // The web player and its share links, as the link-opening journeys serve them (see e2e/playwright.config.ts).
      command: 'npx vite build --outDir dist-link-stub --emptyOutDir --logLevel warn && node e2e/link-stub-server.ts',
      env: { VITE_RELAY_ORIGIN: 'http://127.0.0.1:4174', VITE_E2E_SILENT: '1' },
      cwd: '../..',
      url: 'http://127.0.0.1:4174/',
      reuseExistingServer: false,
      timeout: 120_000,
    },
    {
      // The link server's own page (Report this link), with one seeded link (needs Go).
      command: 'node e2e/capture/landing-server.ts',
      cwd: '../..',
      url: `http://127.0.0.1:${process.env.SM_LANDING_PORT ?? 8899}/api/v1/health`,
      reuseExistingServer: false,
      timeout: 120_000,
    },
    {
      command: 'node e2e/a11y/site-server.ts',
      cwd: '../..',
      url: `http://127.0.0.1:${site}/`,
      reuseExistingServer: false,
      timeout: 30_000,
    },
  ],
});
