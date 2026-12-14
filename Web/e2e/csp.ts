// Every web journey runs under the Content-Security-Policy the web host sends (#6272). The policy is written once, in
// research/B4/deploy/caddy-web.caddy, and read from there, so the tests and the host can't drift apart.
//
// Test-only additions, never in the deployed line: the hash of the silence script the test builds inject inline
// (e2e/silence/, #3375), a report-uri on the link stub server, which writes each violation to a file, and 'unsafe-eval'
// for Playwright's own evaluations (testPolicies says how app code is still held to the deployed line). The config's
// global setup empties that file and its teardown fails the run if a violation was written to it, so a journey that
// only logs a blocked request (and still passes) is caught too.
import { createHash } from 'node:crypto';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';

const repo = fileURLToPath(new URL('../../', import.meta.url));
export const CADDY_WEB = `${repo}research/B4/deploy/caddy-web.caddy`;
/** Where the link stub server writes the violations reported to it (artifacts/ is git-ignored). */
export const VIOLATIONS_FILE = `${repo}artifacts/web-e2e/csp-violations.jsonl`;
export const REPORT_PATH = '/__stub/csp-report';

/** The policy the web host sends, as written in caddy-web.caddy. */
export function webPolicy(caddyfile = readFileSync(CADDY_WEB, 'utf8')): string {
  const lines = [...caddyfile.matchAll(/^\s*header Content-Security-Policy "([^"]+)"\s*$/gm)];
  if (lines.length !== 1) throw new Error(`caddy-web.caddy must send one Content-Security-Policy line, found ${lines.length}`);
  return lines[0][1];
}

/** The CSP source for an inline script's exact text. */
export function scriptHash(text: string): string {
  return `'sha256-${createHash('sha256').update(text, 'utf8').digest('base64')}'`;
}

/**
 * The two policies the test servers send. `reportOnly` is the deployed policy plus the silence script's hash: anything it
 * would block is reported, and fails the run. `enforce` is the same plus `'unsafe-eval'`, only because Playwright itself
 * evaluates strings in the page (`page.evaluate` of code, `waitForFunction`); csp-setup.ts drops the report-only `eval`
 * reports that come from no app file, which are Playwright's (isHarnessEval), and fails on one from any app file.
 */
export function testPolicies(reportOrigin: string): { enforce: string; reportOnly: string } {
  const silence = readFileSync(fileURLToPath(new URL('./silence/silence-script.js', import.meta.url)), 'utf8');
  const directives = webPolicy().split(';').map((part) => part.trim());
  const script = directives.findIndex((part) => part.startsWith('script-src '));
  if (script < 0) throw new Error('the web policy has no script-src');
  directives[script] = `${directives[script]} ${scriptHash(silence)}`;
  directives.push(`report-uri ${reportOrigin}${REPORT_PATH}`);
  const reportOnly = directives.join('; ');
  directives[script] = `${directives[script]} 'unsafe-eval'`;
  return { enforce: directives.join('; '), reportOnly };
}

/**
 * A report Playwright caused, not the app: a string the test harness evaluated, from no script file or from the page
 * itself (browsers differ). Every script of the app is a file under /assets/, so an eval from one of those still fails.
 */
export function isHarnessEval(report: Record<string, unknown>): boolean {
  const file = report['source-file'];
  return report['blocked-uri'] === 'eval' && (typeof file !== 'string' || !/\/assets\//.test(file));
}
