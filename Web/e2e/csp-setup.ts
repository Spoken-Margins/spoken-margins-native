// Global setup and teardown for the web journeys (#6272): start with no recorded Content-Security-Policy violations,
// and fail the run if any page reported one to the link stub server (e2e/csp.ts says why).
import { existsSync, mkdirSync, readFileSync, rmSync } from 'node:fs';
import { dirname } from 'node:path';
import { VIOLATIONS_FILE, isHarnessEval } from './csp.ts';

export default function cspSetup(): () => void {
  mkdirSync(dirname(VIOLATIONS_FILE), { recursive: true });
  rmSync(VIOLATIONS_FILE, { force: true });
  return () => {
    if (!existsSync(VIOLATIONS_FILE)) return;
    const lines = readFileSync(VIOLATIONS_FILE, 'utf8')
      .trim()
      .split('\n')
      .filter((line) => line && !isHarnessEval(JSON.parse(line) as Record<string, unknown>));
    if (lines.length === 0) return;
    throw new Error(`${lines.length} Content-Security-Policy violation(s) reported (${VIOLATIONS_FILE}):\n${lines.slice(0, 10).join('\n')}`);
  };
}
