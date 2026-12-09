"""Code that exists only when share-link creation is on is used only where that flag is on (#6042).

`SM_SHARE_LINK_CREATION` is on in Debug and off in a default Release build (project.yml). Every PR check and `main-t3`
build Debug, so a type declared under `#if SM_SHARE_LINK_CREATION` and used elsewhere with no `#if` compiles on every
check and breaks only the flag-off Release build: PR #5861 (#4647, `a187960`, 2026-12-06) put
`.modifier(ShareLinkConsentPrompt(...))` in `Build23SenderSharingExperience.swift` while `ShareLinkConsentPrompt` is
declared inside `#if SM_SHARE_LINK_CREATION` in `ShareLinkSender.swift`. The first `release-launch` run on `main`
(`1b2af31`) failed to compile on it after 34 minutes. This scan fails on that tree.

The rule: a top-level type or function declared only inside a region that requires the flag is named, outside comments
and string literals, only inside a region that requires it too. `SM_LINK_REPLIES` counts as the same flag, since
project.yml sets it from `SM_SHARE_LINK_CREATION`. A condition joined with `||` or negated requires nothing.
"""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
# Sources the app target compiles with the flag. Tests build in Debug only, where the flag is on, so they are left out.
SOURCE_DIRS = ('App/SpokenMarginsApp', 'App/SharedSources', 'App/Gate2Shared')
FLAGS = ('SM_SHARE_LINK_CREATION', 'SM_LINK_REPLIES')

DIRECTIVE = re.compile(r'^\s*#(if|elseif|else|endif)\b(.*)$')
DECLARATION = re.compile(
    r'^(?:(?:public|internal|fileprivate|private|final|@MainActor|@\w+(?:\([^)]*\))?)\s+)*'
    r'(?:struct|class|enum|protocol|actor|typealias|func)\s+([A-Za-z_]\w*)'
)


def requires_flag(condition):
    """Whether a `#if`/`#elseif` condition can only be true with the flag on."""
    text = condition.split('//', 1)[0].strip()
    if '||' in text:
        return False
    terms = [term.strip().strip('()').strip() for term in text.split('&&')]
    return any(term in FLAGS for term in terms)


def strip_code_line(line):
    """The line without its `//` comment and string literal contents, so words in them are not counted as uses."""
    line = re.sub(r'"(?:\\.|[^"\\])*"', '""', line)
    return line.split('//', 1)[0]


def flag_lines(lines):
    """For each line, whether every build that compiles it has the flag on."""
    stack = []  # per open #if: [this branch requires the flag, an earlier branch already did]
    result = []
    in_block_comment = False
    for line in lines:
        match = None if in_block_comment else DIRECTIVE.match(line)
        if match:
            kind, condition = match.group(1), match.group(2)
            if kind == 'if':
                stack.append([requires_flag(condition), False])
            elif kind == 'elseif' and stack:
                stack[-1] = [requires_flag(condition), stack[-1][1] or stack[-1][0]]
            elif kind == 'else' and stack:
                stack[-1] = [False, True]
            elif kind == 'endif' and stack:
                stack.pop()
            result.append(False)  # a directive line is not code
            continue
        result.append(any(frame[0] for frame in stack))
        if '/*' in line and '*/' not in line.split('/*', 1)[1]:
            in_block_comment = True
        elif in_block_comment and '*/' in line:
            in_block_comment = False
    return result


def swift_files(root):
    for directory in SOURCE_DIRS:
        base = root / directory
        if base.is_dir():
            yield from sorted(base.rglob('*.swift'))


def scan(root):
    """Lines that name a flag-only declaration outside a flag-only region, as `path:line: Name`."""
    files = {}
    flag_only, everywhere = set(), set()
    for path in swift_files(root):
        lines = path.read_text(encoding='utf-8').splitlines()
        flags = flag_lines(lines)
        files[path] = (lines, flags)
        for line, flagged in zip(lines, flags):
            match = DECLARATION.match(line)  # top level only: no indentation
            if match:
                (flag_only if flagged else everywhere).add(match.group(1))
    names = flag_only - everywhere
    if not names:
        return []
    use = re.compile(r'\b(' + '|'.join(sorted(map(re.escape, names))) + r')\b')
    findings = []
    for path, (lines, flags) in files.items():
        in_block_comment = False
        for number, (line, flagged) in enumerate(zip(lines, flags), start=1):
            if in_block_comment:
                if '*/' in line:
                    in_block_comment = False
                continue
            code = strip_code_line(line)
            if '/*' in code:
                if '*/' not in code.split('/*', 1)[1]:
                    in_block_comment = True
                code = code.split('/*', 1)[0]
            if flagged or DIRECTIVE.match(line):
                continue
            for match in use.finditer(code):
                findings.append(f'{path.relative_to(root)}:{number}: {match.group(1)}')
    return findings


class ShareLinkFlagSymbolsTests(unittest.TestCase):
    def test_flag_only_code_is_used_only_under_the_flag(self):
        findings = scan(ROOT)
        self.assertEqual(
            findings, [],
            'These lines name code declared only under #if SM_SHARE_LINK_CREATION, outside that condition. A Release '
            'build with share-link creation off (the default upload) will not compile. Wrap each use in '
            '#if SM_SHARE_LINK_CREATION (#6042):\n' + '\n'.join(findings),
        )

    def test_the_scan_sees_the_6042_break(self):
        lines = [
            '#if SM_SHARE_LINK_CREATION',
            'struct ShareLinkConsentPrompt: ViewModifier {}',
            '#endif',
            'struct Screen: View {',
            '    var body: some View {',
            '        content',
            '            // ShareLinkConsentPrompt in a comment is fine',
            '            .accessibilityLabel("ShareLinkConsentPrompt")',
            '            .modifier(ShareLinkConsentPrompt())',
            '        #if SM_SHARE_LINK_CREATION',
            '            .modifier(ShareLinkConsentPrompt())',
            '        #endif',
            '    }',
            '}',
        ]
        flags = flag_lines(lines)
        self.assertEqual([i + 1 for i, f in enumerate(flags) if f], [2, 11])
        import tempfile
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            (root / 'App/SpokenMarginsApp').mkdir(parents=True)
            (root / 'App/SpokenMarginsApp/Screen.swift').write_text('\n'.join(lines), encoding='utf-8')
            self.assertEqual(scan(root), ['App/SpokenMarginsApp/Screen.swift:9: ShareLinkConsentPrompt'])

    def test_conditions(self):
        self.assertTrue(requires_flag(' SM_SHARE_LINK_CREATION'))
        self.assertTrue(requires_flag(' SM_LINK_REPLIES && SM_SHARE_LINK_CREATION'))
        self.assertTrue(requires_flag(' canImport(UIKit) && SM_SHARE_LINK_CREATION // why'))
        self.assertFalse(requires_flag(' DEBUG || SM_SHARE_LINK_CREATION'))
        self.assertFalse(requires_flag(' !SM_SHARE_LINK_CREATION'))
        self.assertFalse(requires_flag(' canImport(UIKit)'))

    def test_else_branch_is_not_flag_only(self):
        lines = ['#if SM_SHARE_LINK_CREATION', 'a', '#else', 'b', '#endif', 'c']
        self.assertEqual(flag_lines(lines), [False, True, False, False, False, False])


if __name__ == '__main__':
    unittest.main()
