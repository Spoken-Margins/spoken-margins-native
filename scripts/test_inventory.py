"""Shared, fail-closed test selection and contract inventory for local verification."""
import importlib.util
import json
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]


def swift_tests(directory):
    tests = set()
    for path in sorted(directory.rglob('*.swift')):
        # These suites use XCTestCase directly. Unknown test syntax is caught by
        # execution-vs-selection reconciliation, not silently counted as passing.
        source = path.read_text()
        classes = list(re.finditer(r'\bclass\s+(\w+)\s*:\s*XCTestCase\b', source))
        for index, match in enumerate(classes):
            end = classes[index + 1].start() if index + 1 < len(classes) else len(source)
            for method in re.findall(r'\bfunc\s+(test\w+)\s*\(', source[match.end():end]):
                tests.add(f'{match[1]}/{method}')
    return tests


def target_tests(root, name):
    if name == 'SpokenMarginsAppTests':
        return swift_tests(root / 'App/SpokenMarginsAppTests') - swift_tests_in_file(
            root / 'App/SpokenMarginsAppTests/Gate4WatchPackageRenderTests.swift')
    if name == 'SpokenMarginsAppUITests':
        return swift_tests(root / 'App/SpokenMarginsAppUITests')
    raise ValueError(f'Unclassified test target: {name}')


def swift_tests_in_file(path):
    source = path.read_text()
    name = re.search(r'\bclass\s+(\w+)\s*:\s*XCTestCase\b', source).group(1)
    return {f'{name}/{m}' for m in re.findall(r'\bfunc\s+(test\w+)\s*\(', source)}


def matches(test, selector):
    selector = selector.removesuffix('()')
    return test == selector or test.startswith(selector + '/')


def plan_tests(root, name):
    plan = json.loads((root / f'TestPlans/{name}.xctestplan').read_text())
    selected = set()
    for target in plan['testTargets']:
        if target.get('skipped', False):
            raise ValueError(f'{name}: skipping an entire target needs explicit disposition')
        target_name = target['target']['name']
        available = target_tests(root, target_name)
        for field in ('selectedTests', 'skippedTests'):
            for selector in target.get(field, []):
                if not any(matches(test, selector) for test in available):
                    raise ValueError(f'{name}: stale {field} selector {selector}')
        included = target.get('selectedTests')
        skipped = target.get('skippedTests', [])
        selected.update(f'{target_name}/{test}' for test in available
                        if (included is None or any(matches(test, s) for s in included))
                        and not any(matches(test, s) for s in skipped))
    if not selected:
        raise ValueError(f'{name}: selects no tests')
    return selected


# A script that launches with the Library's state filter on "all" finds an item the default view may hide, so the
# journey it is listed under says so rather than claiming the item is "found in the Library" (#4315, J14).
WIDENED_LIBRARY_FILTER = re.compile(r'"-libraryListeningStateFilter"\s*,\s*"all"')


def scripted_journey_errors(root):
    """TestPlans/scripted-journeys.json: which UI test scripts the journeys run runs (#445).

    Only `gating` scripts can turn a journeys run red; `probation` scripts run and are reported.
    Each entry names an existing SpokenMarginsAppUITests class or method and the journey it covers.
    A probation entry may carry `"batch": N` (default 1): the journeys plan runs probation one step per batch, lowest
    first, so a time cap cuts the newest batch and never the older scripts (#3342). A new addition takes a new batch.
    """
    try:
        listing = json.loads((root / 'TestPlans/scripted-journeys.json').read_text())
    except (OSError, ValueError) as error:
        return [f'scripted-journeys.json: {error}']
    if not (isinstance(listing, dict) and listing.get('version') == 1
            and set(listing) == {'version', 'gating', 'probation'}
            and all(isinstance(listing[status], list) for status in ('gating', 'probation'))):
        return ['scripted-journeys.json: expected version 1 with exactly "gating" and "probation" lists']
    available = target_tests(root, 'SpokenMarginsAppUITests')
    sources = {}
    for path in sorted((root / 'App/SpokenMarginsAppUITests').glob('*.swift')):
        source = path.read_text()
        if found := re.search(r'\bclass\s+(\w+)\s*:\s*XCTestCase\b', source):
            sources[found.group(1)] = source
    errors, seen = [], []
    for status in ('gating', 'probation'):
        for entry in listing[status]:
            test = entry.get('test') if isinstance(entry, dict) else None
            name = test.removeprefix('SpokenMarginsAppUITests/').removesuffix('()') if isinstance(test, str) else ''
            if not isinstance(test, str) or name == test or not any(matches(t, name) for t in available):
                errors.append(f'scripted-journeys.json: {status} names no SpokenMarginsAppUITests test: {test!r}')
                continue
            if not str(entry.get('journey', '')).strip():
                errors.append(f'scripted-journeys.json: {status} entry {test!r} names no journey')
            elif (WIDENED_LIBRARY_FILTER.search(sources.get(name.split('/')[0], ''))
                  and 'all-items filter' not in str(entry['journey'])):
                errors.append(f'scripted-journeys.json: {test!r} launches with the Library on all items, which proves '
                              f'nothing about its default view; say "under the all-items filter" in its journey')
            batch = entry.get('batch')
            if 'batch' in entry and (status != 'probation' or isinstance(batch, bool) or not isinstance(batch, int)
                                     or batch < 1):
                errors.append(f'scripted-journeys.json: {test!r} has a "batch" that is not a whole number from 1 '
                              f'on a probation entry: {batch!r}')
            # A class in one list and one of its methods in another would leave its status ambiguous.
            for other, other_status in seen:
                if matches(name, other) or matches(other, name):
                    errors.append(f'scripted-journeys.json: {test!r} ({status}) is also listed as {other!r} '
                                  f'({other_status})')
            seen.append((name, status))
    return errors


def probation_batches(root=ROOT):
    """{test ID: batch} for the probation entries that name a batch; the rest are batch 1."""
    listing = json.loads((root / 'TestPlans/scripted-journeys.json').read_text())
    return {entry['test'].removesuffix('()'): entry['batch'] for entry in listing['probation'] if 'batch' in entry}


def scripted_journeys(root=ROOT):
    """The scripted journeys the integration run runs, as {'gating': [...], 'probation': [...]} test IDs."""
    if errors := scripted_journey_errors(root):
        raise ValueError('; '.join(errors))
    listing = json.loads((root / 'TestPlans/scripted-journeys.json').read_text())
    return {status: [entry['test'].removesuffix('()') for entry in listing[status]]
            for status in ('gating', 'probation')}


# The plans a job runs besides the scripted journeys: ops/testdesk/sm_integration_run.py runs `--plan app`
# (AppBehavior: app tests only) and `--plan tour` (ScreenTour) on each tip of `main`, and `--plan journeys`
# (scripted-journeys.json) when a phone build is cut or the owner says upload (#3669). The retired plans (UISeams,
# Smoke, Release) are run by no job, so they don't count here (#3342).
INTEGRATION_UI_PLANS = ('ScreenTour',)


def unrun_ui_tests(root=ROOT):
    """UI test methods that no job runs: not in scripted-journeys.json and not in a plan the integration run runs.

    A test no job runs neither blocks nor catches anything (the 2026-10-21 rule). The way out is to list it under
    `probation` in TestPlans/scripted-journeys.json, or to delete it. A malformed listing is reported by
    scripted_journey_errors, so it adds nothing here.
    """
    prefix = 'SpokenMarginsAppUITests/'
    run = set()
    for plan in INTEGRATION_UI_PLANS:
        run |= {test.removeprefix(prefix) for test in plan_tests(root, plan)}
    if scripted_journey_errors(root):
        return []  # the listing's own errors are reported; don't bury them under every UI test
    listing = scripted_journeys(root)
    selectors = [entry.removeprefix(prefix) for status in listing.values() for entry in status]
    return sorted(test for test in target_tests(root, 'SpokenMarginsAppUITests')
                  if test not in run and not any(matches(test, selector) for selector in selectors))


def validate(root=ROOT):
    errors = []
    inventory = json.loads((root / 'validation/test-inventory.json').read_text())
    traces = {p.stem for p in (root / 'Contracts/traces').glob('*.json')}
    dispositions = inventory['traces']
    if traces != set(dispositions):
        errors.append(f'Trace disposition mismatch: {sorted(traces ^ set(dispositions))}')
    harness = (root / 'Packages/SessionKit/Tests/SessionKitTraceTests/TraceReplayTests.swift').read_text()
    mappings = dict(re.findall(r'func (test\w+)\(\) throws \{ try TraceHarness\(traceName: "([^"]+)"\)', harness))
    active = {name: spec['test'].split('/')[-1] for name, spec in dispositions.items() if spec['status'] == 'active'}
    if {name: method for method, name in mappings.items()} != active:
        errors.append('Executable trace methods differ from active trace inventory')
    for name, spec in dispositions.items():
        if spec['status'] not in ('active', 'deferred', 'archived'):
            errors.append(f'{name}: unknown disposition')
        if spec['status'] != 'active' and not spec.get('reason', '').strip():
            errors.append(f'{name}: missing omission reason')
    spec = importlib.util.spec_from_file_location('contract_validator', root / 'scripts/validate-contracts.py')
    validator = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(validator)
    contracts = root / 'Contracts'
    covered = {p for rule in validator.PATH_SCHEMA_RULES + validator.NEGATIVE_PATH_SCHEMA_RULES
               for p in contracts.glob(rule[0])}
    unclassified = set(contracts.glob('fixtures/**/*.json')) - covered
    if unclassified:
        errors.append('Fixtures without schema coverage: ' + ', '.join(str(p) for p in sorted(unclassified)))
    persistence = contracts / 'fixtures/persistence'
    described = {persistence / json.loads(p.read_text())['database'] for p in persistence.glob('*.json')}
    if set(persistence.glob('*.sqlite')) != described:
        errors.append('Prior-build database fixture/provenance mismatch')
    for pattern, *_ in validator.PATH_SCHEMA_RULES:
        if not list(contracts.glob(pattern)) and not inventory.get('emptySchemaSelections', {}).get(pattern):
            errors.append(f'Empty fixture/schema selection: {pattern}')
    try:
        behavior, adapters = (plan_tests(root, p) for p in ('AppBehavior', 'AudioAdapters'))
        all_app = {f'SpokenMarginsAppTests/{t}' for t in target_tests(root, 'SpokenMarginsAppTests')}
        if behavior & adapters or {t for t in behavior | adapters if not t.startswith('SpokenMarginsAppUITests/')} != all_app:  # TEMP (#5360)
            errors.append('AppBehavior and AudioAdapters must partition all active app tests')
        release = plan_tests(root, 'Release')
        all_ui = {f'SpokenMarginsAppUITests/{t}' for t in target_tests(root, 'SpokenMarginsAppUITests')}
        if release != all_app | all_ui:
            errors.append('Release must include all active app and UI tests')
        for plan in ('UISeams', 'Smoke', 'ScreenTour'):
            if not plan_tests(root, plan) <= all_ui:
                errors.append(f'{plan}: non-UI test selected')
        if unrun := unrun_ui_tests(root):
            errors.append(f'{len(unrun)} UI tests run in no job (list each under "probation" in '
                          'TestPlans/scripted-journeys.json, or delete it): ' + ', '.join(unrun))
    except (ValueError, KeyError) as error:
        errors.append(str(error))
    errors += scripted_journey_errors(root)
    return errors


if __name__ == '__main__':
    failures = validate()
    for failure in failures:
        print(failure)
    print('Test inventory: ' + ('FAILED' if failures else 'passed'))
    raise SystemExit(bool(failures))
