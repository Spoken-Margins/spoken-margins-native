#!/usr/bin/env python3
"""Did every Android Kotlin test really run and pass? Reads Gradle's result files after testDebugUnitTest (#7259).

Gradle is green when a test skips (`assumeTrue`, as 111 of ours do without the Swift core) or when a task runs
nothing. This fails on: a failed test; a skipped test that is not in Android/scripts/allowed-skips.txt; and a module
with fewer results than the @Test functions in its sources. Usage: android_test_results.py [Android folder]
"""
import re
import sys
from pathlib import Path
from xml.etree import ElementTree

ANDROID = Path(__file__).resolve().parents[1] / 'Android'
TEST = re.compile(r'@(?:org\.junit\.)?Test\b')
COMMENT = re.compile(r'/\*.*?\*/|//[^\n]*', re.S)


def declared(module):
    """The @Test functions in a module's unit test sources, comments aside."""
    return sum(len(TEST.findall(COMMENT.sub('', source.read_text(errors='replace'))))
               for folder in ('src/test', 'src/testDebug')
               for source in (module / folder).rglob('*') if source.suffix in ('.kt', '.java'))


def modules(android):
    """Every folder with a Gradle build file and unit tests."""
    return sorted(build.parent for build in android.rglob('build.gradle.kts') if declared(build.parent))


def allowed(android):
    lines = (android / 'scripts/allowed-skips.txt').read_text().splitlines()
    return {line.strip() for line in lines if line.strip() and not line.startswith('#')}


def problems(android):
    """(what is wrong, tests run, tests skipped)."""
    wrong, ran, skipped = [], 0, 0
    may_skip = allowed(android)
    found = modules(android)
    if not found:
        wrong.append(f'no module with tests under {android}')
    for module in found:
        name = module.relative_to(android).as_posix()
        cases = [case for result in sorted((module / 'build/test-results/testDebugUnitTest').glob('*.xml'))
                 for case in ElementTree.parse(result).getroot().iter('testcase')]
        if len(cases) < declared(module):
            wrong.append(f'{name}: {len(cases)} results for {declared(module)} @Test functions, so tests did not run')
        for case in cases:
            test = f'{case.get("classname")}#{case.get("name")}'
            if case.find('skipped') is not None:
                skipped += 1
                if test not in may_skip:
                    wrong.append(f'skipped, and not in allowed-skips.txt: {test}')
            elif case.find('failure') is not None or case.find('error') is not None:
                ran += 1
                wrong.append(f'failed: {test}')
            else:
                ran += 1
    return wrong, ran, skipped


def main(argv):
    wrong, ran, skipped = problems(Path(argv[1]).resolve() if len(argv) > 1 else ANDROID)
    print(f'Android Kotlin tests: {ran} ran, {skipped} skipped, {len(wrong)} problem(s).')
    for line in wrong:
        print(f'::error title=android-tests::{line}')
    return 1 if wrong else 0


if __name__ == '__main__':
    sys.exit(main(sys.argv))
