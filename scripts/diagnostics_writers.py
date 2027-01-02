#!/usr/bin/env python3
"""Every place in the app that writes a Diagnostics line, and the values each one puts in it (#7212).

The export's scrubber knows shapes: addresses, paths, quoted file names, item ids. A title or a Margin's words
have no shape, so they must never be written. This lists every writer and every value it writes that is not
plain text in the source, and `test_diagnostics_writers.py` fails on one nobody has looked at.

  python3 scripts/diagnostics_writers.py     print each value that needs a decision, as file<TAB>expression
"""
import re
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SOURCES = ('App', 'Packages/SessionKit/Sources')

# A call that writes, by how it is spelled. `diagnostics(` is the closure SessionKit's pickups are handed.
CALL = re.compile(
    r'(?<![\w])(?:recordDeveloperDiagnostic|recordDiagnostic\??|recordEpisodeMapDiagnostic|recordPlaybackEvent'
    r'|(?:playbackEventRecording|developerRecording|recording|log|recorder)\??\.record'
    r'|(?:runtimeDiagnostics|pinnedDiagnostics|pinned|diagnostics)\??\.(?:keep|set)'
    r'|(?<![.\w])diagnostics\??)\(')
SUBSCRIPT = re.compile(r'(?<![\w])diagnostics\??\[')
# The whole dictionary assigned, or added to.
WHOLE = re.compile(r'(?<![\w])diagnostics\??(?:\s*\+?=(?!=)|\.(?:merge|merging|updateValue)\()')
# Closures and helpers that hand their argument on to Diagnostics, by the file that calls them.
FORWARDERS = {'PreparedAudioCoordinator.swift': 'report', 'SharedLinkVoiceover.swift': 'note',
              'HeadphoneEndGestureMonitor.swift': 'record|log'}
# A function that builds a dictionary of Diagnostics fields: its whole body is a writer.
BUILDER = re.compile(r'\b(?:func\s+\w*(?:[Dd]iagnostics?|[Ff]ields)\w*\s*\(|var\s+\w*[Ff]ields\w*(?=\s*:))')

# Values passed through one of these can't carry text the listener chose or an address.
REDACTORS = ('SafeErrorText.describe(', 'SafeErrorText.decodingDetail(', 'DeveloperDiagnosticRecording.token(',
             'DiagnosticsExport.token(', 'Self.token(', 'token(', 'type(of:', 'String(describing: type(of:',
             'SharedMarginsImportMessage.diagnosticDetail(', 'InterruptionResumeRetrier.describe(')


def mask(text):
    """`text` with comments and the insides of string literals blanked, at the same length; the code inside
    `\\( … )` stays."""
    out = list(text)
    stack = []  # ['str', quote] or ['interp', depth]
    i, n = 0, len(text)
    while i < n:
        top = stack[-1] if stack else None
        if top and top[0] == 'str':
            quote = top[1]
            if text.startswith('\\(', i):
                stack.append(['interp', 0])
                i += 2
            elif text[i] == '\\':
                out[i:i + 2] = '__'
                i += 2
            elif text.startswith(quote, i):
                stack.pop()
                i += len(quote)
            else:
                if text[i] != '\n':
                    out[i] = '_'
                i += 1
            continue
        if text.startswith('//', i):
            end = text.find('\n', i)
            end = n if end < 0 else end
            out[i:end] = ' ' * (end - i)
            i = end
        elif text.startswith('/*', i):
            end = text.find('*/', i + 2)
            end = n if end < 0 else end + 2
            out[i:end] = [c if c == '\n' else ' ' for c in text[i:end]]
            i = end
        elif text.startswith('"""', i):
            stack.append(['str', '"""'])
            i += 3
        elif text[i] == '#' and re.match(r'#+"', text[i:i + 4]):
            hashes = len(text[i:]) - len(text[i:].lstrip('#'))
            end = text.find('"' + '#' * hashes, i + hashes + 1)
            end = n if end < 0 else end
            out[i + hashes + 1:end] = '_' * (end - i - hashes - 1)
            i = end + hashes + 1
        elif text[i] == '"':
            stack.append(['str', '"'])
            i += 1
        else:
            if top:
                if text[i] == '(':
                    top[1] += 1
                elif text[i] == ')':
                    if top[1] == 0:
                        stack.pop()
                    else:
                        top[1] -= 1
            i += 1
    return ''.join(out)


def close_of(code, start):
    """The index of the bracket that closes the one at `start`."""
    depth = 0
    for i in range(start, len(code)):
        if code[i] in '([{':
            depth += 1
        elif code[i] in ')]}':
            depth -= 1
            if depth == 0:
                return i
    return len(code) - 1


def statement_end(code, start):
    """The end of the expression that starts at `start`: a line end outside brackets that no operator carries over."""
    depth = 0
    for i in range(start, len(code)):
        c = code[i]
        if c in '([{':
            depth += 1
        elif c in ')]}':
            if depth == 0:
                return i
            depth -= 1
        elif c == ';' and depth == 0:
            return i
        elif c == '\n' and depth == 0:
            before = code[start:i].rstrip()
            after = code[i + 1:].lstrip()
            if before and not before.endswith(('?', ':', '+', '=', '&&', '||')) \
                    and not after.startswith(('?', ':', '+', '.', '&&', '||')):
                return i
    return len(code)


def split(code, start, end, separator):
    """The (start, end) pieces of code[start:end] between separators that sit outside brackets."""
    depth, last, pieces = 0, start, []
    for i in range(start, end):
        if code[i] in '([{':
            depth += 1
        elif code[i] in ')]}':
            depth -= 1
        elif code[i] == separator and depth == 0:
            pieces.append((last, i))
            last = i + 1
    pieces.append((last, end))
    return pieces


def values(text, code, start, end):
    """The values in code[start:end] that are not plain source text, as (dictionary key or '', the value as written)."""
    while start < end and code[start].isspace():
        start += 1
    while end > start and code[end - 1].isspace():
        end -= 1
    if start >= end:
        return []
    if code[start] == '[' and close_of(code, start) == end - 1:
        found = []
        for a, b in split(code, start + 1, end - 1, ','):
            pair = split(code, a, b, ':')
            inner = values(text, code, pair[-1][0] if len(pair) > 1 else a, b)
            key = ' '.join(text[a:pair[0][1]].split()) if len(pair) > 1 else ''
            found += [(f'[{key}]' + under, value) for under, value in inner]
        return found
    if code[start] == '"':
        # One whole literal is only its interpolations; a literal joined to or choosing something else is a value.
        bare, i = [], start
        while i < end:
            if text.startswith('\\(', i) and code[i] != '_':
                i = close_of(code, i + 1) + 1
                continue
            bare.append(code[i])
            i += 1
        if re.fullmatch(r'"_*"|"""[_\s]*"""', ''.join(bare)):
            return interpolations(text, code, start, end)
    return [('', ' '.join(text[start:end].split()))]


def interpolations(text, code, start, end):
    found, i = [], start
    while True:
        i = text.find('\\(', i, end)
        if i < 0:
            return found
        close = close_of(code, i + 1)
        found += values(text, code, i + 2, close)
        i = close + 1


def safe_by_form(expression):
    """Forms that can't carry listener text whatever their type: counts, numbers, literals, a redactor's output,
    and a choice between such things."""
    e = expression.strip()
    if re.fullmatch(r'-?\d+|true|false|nil|"[^"\\]*"', e):
        return True
    if re.fullmatch(r'[\w.?!]*\.(?:count|isEmpty|rawValue)(?:\s*[-+]\s*\d+)?', e):
        return True
    for redactor in REDACTORS:
        if e.startswith(redactor) and e.endswith(')') and close_of(mask(e), e.index('(')) == len(e) - 1:
            return True
    if e.startswith('String(') and e.endswith(')') and safe_by_form(e[len('String('):-1]):
        return True
    ternary = re.fullmatch(r'[^?"]+\?\s*("[^"\\]*"|-?\d+)\s*:\s*("[^"\\]*"|-?\d+)', e)
    if ternary:
        return True
    return False


def writes(text, name=''):
    """(line, where it is written, value) for every value a writer in this file writes. "Where" is the key or call,
    so a reason given for a value under one key doesn't cover the same words written under another."""
    code = mask(text)
    written = lambda a, b: ' '.join(text[a:b].split())
    spans = []
    calls = list(CALL.finditer(code))
    if name in FORWARDERS:
        calls += re.finditer(rf'(?<![\w.])(?:{FORWARDERS[name]})\??\(', code)
    for match in calls:
        if code[:match.start()].endswith('func '):
            continue
        open_paren = match.end() - 1
        arguments = split(code, open_paren + 1, close_of(code, open_paren), ',')
        target = match[0].rstrip('(?')
        first = written(*arguments[0])
        if len(arguments) > 1 and first.startswith('"'):
            target += f'({first})'
        for a, b in arguments:
            label = re.match(r'\s*\w+\s*:', code[a:b])
            spans.append((target, a + (label.end() if label else 0), b))
    for match in SUBSCRIPT.finditer(code):
        close = close_of(code, match.end() - 1)
        assign = re.compile(r'\s*\+?=(?!=)').match(code, close + 1)
        if assign:
            spans.append((f'[{written(match.end(), close)}]', assign.end(), statement_end(code, assign.end())))
    for match in WHOLE.finditer(code):
        if re.search(r'\b(?:var|let)\s+$', code[:match.start()]):
            continue
        if match[0].endswith('('):
            open_paren = match.end() - 1
            spans.append(('merge', *split(code, open_paren + 1, close_of(code, open_paren), ',')[0]))
        else:
            spans.append(('diagnostics', match.end(), statement_end(code, match.end())))
    found = []
    for target, a, b in spans:
        found += [(text.count('\n', 0, a) + 1, target + under, v) for under, v in values(text, code, a, b)]
    for match in BUILDER.finditer(code):
        params_end = close_of(code, match.end() - 1) if match[0].endswith('(') else match.end()
        brace = code.find('{', params_end)
        returns = r'->\s*\[String\s*:\s*String\]' if match[0].endswith('(') else r':\s*\[String\s*:\s*String\]\s*$'
        if brace < 0 or not re.search(returns, code[params_end:brace]):
            continue
        end = close_of(code, brace)
        builder = match[0].split()[1].rstrip('(')
        # Every dictionary value and interpolation in the body.
        entries, inside = [], []
        for entry in re.compile(r'(?:(\["_*"\])\s*=|(?<=[\[,\n])\s*("_*")\s*:)').finditer(code, brace, end):
            group = 1 if entry[1] else 2
            key = written(*entry.span(group)).strip('[]')
            stop = split(code, entry.end(), statement_end(code, entry.end()), ',')[0][1]
            inside.append((entry.end(), stop))
            entries += [(text.count('\n', 0, entry.end()) + 1, f'{builder}[{key}]' + under, v)
                        for under, v in values(text, code, entry.end(), stop)]
        # Interpolations elsewhere in the body; those inside an entry are already counted under its key.
        i = text.find('\\(', brace, end)
        while i >= 0:
            close = close_of(code, i + 1)
            if not any(a <= i < b for a, b in inside):
                entries += [(text.count('\n', 0, i) + 1, builder + under, v) for under, v in values(text, code, i + 2, close)]
            i = text.find('\\(', close, end)
        found += entries
    return found


def unreviewed_candidates(root=ROOT):
    """{(relative path, where, value): the lines it is written on} for every value that is not safe by form."""
    found = {}
    for source in SOURCES:
        for path in sorted((root / source).rglob('*.swift')):
            relative = path.relative_to(root).as_posix()
            # ListeningSignalCollector writes the listening-signals log, which is a separate export (#5870).
            if 'Tests' in relative or relative.endswith('/ListeningSignalCollector.swift'):
                continue
            for line, where, value in writes(path.read_text(), path.name):
                if not safe_by_form(value):
                    found.setdefault((relative, where, value), []).append(line)
    return found


if __name__ == '__main__':
    for (path, where, value), lines in sorted(unreviewed_candidates().items()):
        print(f'{path.split("Sources/")[-1]}:{lines[0]}\t{where}\t{value}\t{len(lines)}')
