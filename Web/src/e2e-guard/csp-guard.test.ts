// Guard for #6272: the web journeys run under the Content-Security-Policy the web host sends, read from
// research/B4/deploy/caddy-web.caddy, and the test servers loosen it only where Playwright needs it.
import { test } from 'node:test';
import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import { fileURLToPath } from 'node:url';
import { FRAME_ESCAPE_SCRIPT } from '../app/frame-escape.ts';
import { isHarnessEval, scriptHash, testPolicies, webPolicy } from '../../e2e/csp.ts';

const web = fileURLToPath(new URL('../../', import.meta.url));
const directives = (policy: string) => policy.split(';').map((part) => part.trim());

test('the deployed web policy forbids eval, inline script and framing, and lets the ink animations run', () => {
  const policy = webPolicy();
  const script = directives(policy).find((part) => part.startsWith('script-src '))!;
  assert.ok(!policy.includes("'unsafe-eval'"));
  assert.ok(!script.includes("'unsafe-inline'"));
  assert.ok(directives(policy).includes("frame-ancestors 'none'"));
  const ink = readFileSync(`${web}../Design/ink-journeys/index.html`, 'utf8');
  const inline = /<script>([\s\S]*?)<\/script>/.exec(ink)![1]!;
  assert.ok(script.includes(scriptHash(inline)), 'the ink animations run in a srcdoc frame under this policy: their script needs its hash');
  assert.ok(script.includes(scriptHash(FRAME_ESCAPE_SCRIPT)), 'Escape inside the frame is heard by an inline script too (#6582): it needs its hash');
});

test('webPolicy refuses a Caddyfile with no policy line or two', () => {
  assert.throws(() => webPolicy('app.spokenmargins.com {\n}\n'), /found 0/);
  const line = `\theader Content-Security-Policy "default-src 'self'"\n`;
  assert.throws(() => webPolicy(`x {\n${line}${line}}\n`), /found 2/);
});

test('the test policies are the deployed one plus only the silence hash, the report-uri and, enforced, unsafe-eval', () => {
  const deployed = directives(webPolicy());
  const { enforce, reportOnly } = testPolicies('http://127.0.0.1:4174');
  const silence = scriptHash(readFileSync(`${web}e2e/silence/silence-script.js`, 'utf8'));
  const strip = (policy: string) =>
    directives(policy)
      .filter((part) => !part.startsWith('report-uri '))
      .map((part) => part.replace(` ${silence}`, '').replace(" 'unsafe-eval'", ''));
  assert.deepEqual(strip(reportOnly), deployed);
  assert.deepEqual(strip(enforce), deployed);
  assert.ok(!reportOnly.includes("'unsafe-eval'"), 'the report-only policy is what holds app code to no eval');
  assert.ok(directives(reportOnly).includes('report-uri http://127.0.0.1:4174/__stub/csp-report'));
});

test('only an eval from outside the app files is the harness; an app file eval or any other block fails the run', () => {
  assert.equal(isHarnessEval({ 'blocked-uri': 'eval', 'line-number': 6 }), true);
  assert.equal(isHarnessEval({ 'blocked-uri': 'eval', 'source-file': 'http://127.0.0.1:4174/l/vectorvoice01' }), true);
  assert.equal(isHarnessEval({ 'blocked-uri': 'eval', 'source-file': 'http://127.0.0.1:4174/assets/index-abc.js' }), false);
  assert.equal(isHarnessEval({ 'blocked-uri': 'eval', 'source-file': 'http://127.0.0.1:4173/assets/opt-in/worker-abc.js' }), false);
  assert.equal(isHarnessEval({ 'blocked-uri': 'inline', 'violated-directive': 'script-src' }), false);
  assert.equal(isHarnessEval({ 'blocked-uri': 'https://evil.example/x.js' }), false);
});

test('every web server of the journeys config sends both policies', () => {
  const config = readFileSync(`${web}e2e/playwright.config.ts`, 'utf8');
  const servers = config.slice(config.indexOf('webServer:')).split(/(?=\bcommand:)/).slice(1);
  assert.ok(servers.length >= 2);
  for (const server of servers) {
    assert.match(server, /SM_E2E_CSP:\s*csp\.enforce/);
    assert.match(server, /SM_E2E_CSP_REPORT_ONLY:\s*csp\.reportOnly/);
  }
  assert.match(config, /globalSetup:\s*'\.\/csp-setup\.ts'/);
});
