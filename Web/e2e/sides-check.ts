// hosted-web runs the suite in two parts, on Linux and on a Mac (#6840, SM_E2E_SIDE in playwright.config.ts). This
// lists all three and fails unless every test of the whole suite is on exactly one side.
import { execFileSync } from 'node:child_process';
import { fileURLToPath } from 'node:url';

interface Suite { specs?: { id: string; file: string; title: string; tests: { projectName: string }[] }[]; suites?: Suite[] }

function list(side: string): string[] {
  const output = execFileSync('npx', ['playwright', 'test', '-c', 'e2e/playwright.config.ts', '--list', '--reporter=json'], {
    cwd: fileURLToPath(new URL('..', import.meta.url)),
    env: { ...process.env, SM_E2E_SIDE: side, PLAYWRIGHT_JSON_OUTPUT_NAME: '' },
    encoding: 'utf8',
    maxBuffer: 64 * 1024 * 1024,
  });
  const found: string[] = [];
  const walk = (suite: Suite) => {
    for (const spec of suite.specs ?? []) for (const test of spec.tests) found.push(`[${test.projectName}] ${spec.file} ${spec.id} ${spec.title}`);
    for (const child of suite.suites ?? []) walk(child);
  };
  for (const suite of (JSON.parse(output) as { suites: Suite[] }).suites) walk(suite);
  return found;
}

const all = list('');
const linux = list('linux');
const mac = list('mac');
const split = [...linux, ...mac].sort();
const missing = all.filter((test) => !split.includes(test));
const twice = split.filter((test, i) => test === split[i - 1]);
console.log(`Whole suite ${all.length}: ${linux.length} on Linux, ${mac.length} on a Mac.`);
if (!linux.length || !mac.length || missing.length || twice.length || split.length !== all.length) {
  console.error(`The two sides are not the whole suite.\nOn neither: ${missing.join('; ') || 'none'}\nOn both: ${twice.join('; ') || 'none'}`);
  process.exit(1);
}
