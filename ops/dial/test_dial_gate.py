"""Host tests for the Dial gate (#589). Run: python3 -m unittest ops/dial/test_dial_gate.py"""
import contextlib
import datetime as dt
import io
import json
import sys
import unittest
from pathlib import Path
from unittest import mock

sys.path.insert(0, str(Path(__file__).parent))
import dial_gate as g  # noqa: E402

BODY = """Tap one box in each group.

**Mode**
- [ ] Off: nothing new starts
- [x] Paced: keep threads going
- [ ] Cloud max: keep threads going even with the Mac offline

**Threads**
- [ ] 1
- [ ] 2
- [x] 3
- [ ] 4

**Stop line** (weekly usage; new work holds 3 points below it)
- [ ] 80%
- [x] 97%

**Refill when**
- [ ] Any slot opens
- [ ] 1 thread left
- [ ] No threads left

**Finish by**
- [ ] Sat 7 AM (the weekly reset)
- [x] Fri noon
- [ ] Fri 7 AM

---
- [x] a stray ticked box after the rule is ignored
"""

NOW = dt.datetime(2026, 10, 1, 13, 0, tzinfo=dt.timezone.utc)


def ts(d):
    return d.strftime('%Y-%m-%dT%H:%M:%SZ')


def tick(percent, at, extra=''):
    return {'body': f'**time (Mac tick)** · next x\n- pace: Claude {percent}% used, 70% of the week gone{extra}',
            'author_association': 'OWNER', 'created_at': ts(at)}


# Real ticks from #337: the plain form, and the bold one the Mac has written since 2026-12-25 (#7053).
PLAIN_TICK = '**2026-09-30 20:19 EDT (Mac tick)** · next `208ff2c`\n- pace: Claude 81% used (up 2), 65% of the week gone (16 over the line); five-hour 30%. Codex 23% used. Usage breaker stays tripped; no new alert.\n- advice for dispatch: HALT (usage breaker): start no new threads.'
BOLD_TICK = '**12:32 AM CST, Dec 27 (Mac tick)** · main `56ff621`\n- pace: Claude **3% used**, about 11% of the week gone (under the line; resets Jan 2 5:00 AM CST); five-hour not shown by the tool. Dial: Paced (stop 97%). Codex 0% used, 0% of its week gone.\n- advice for dispatch: breaker clear; more than 5 points under pace and the runner is empty, so start more threads.'


def posted(body, at):
    return {'body': body, 'author_association': 'OWNER', 'created_at': ts(at)}


class UsageNumber(unittest.TestCase):
    def read(self, *bodies):
        return g.parse_usage([posted(b, NOW - dt.timedelta(minutes=30 - i)) for i, b in enumerate(bodies)])

    def test_real_ticks_plain_and_bold(self):
        for body, want in ((PLAIN_TICK, 81), (BOLD_TICK, 3)):
            u = self.read(body)
            self.assertEqual((u['usage']['percent'], u['unreadable']), (want, None))

    def test_other_bold_placings(self):
        for text in ('Claude **40%** used', '**Claude 40% used**', 'Claude **40% used**'):
            self.assertEqual(self.read(text)['usage']['percent'], 40, text)

    def test_a_newer_tick_it_cannot_read_holds_paced_rather_than_reading_low(self):
        for odd in ('Claude **~93% used**', 'Claude 92.5% used', '**Claude** 93% used', 'Claude unknown'):
            u = self.read(BOLD_TICK, f'**x (Mac tick)**\n- pace: {odd}, 9% of the week gone')
            self.assertEqual(u['usage']['percent'], 3, odd)
            self.assertIsNotNone(u['unreadable'], odd)
            d = g.decide(NOW, g.parse_dial(BODY), u, 5, None, {}, 0)
            self.assertFalse(d['fire'], odd)
            self.assertIn("can't be read", d['why'])
            self.assertIn("can't be read", g.status_text(NOW, g.parse_dial(BODY), u, 5, None, {}, d, []))

    def test_a_reworded_tick_or_one_under_a_banner_holds_too(self):
        for body in ('**x (Mac tick)**\n- Pace: Claude **~93% used**', '**x (Mac tick)**\n- usage: Claude **~93% used**',
                     '**x (Mac tick)**\n- pace: claude 93% used', '**x (Mac tick)**\n- pace:\n  - Claude **~93% used**',
                     '**CoreSimulator is older than Xcode expects**\n\n**x (Mac tick)**\n- pace: Claude **~93% used**'):
            self.assertIsNotNone(self.read(BOLD_TICK, body)['unreadable'], body)

    def test_a_comment_that_only_mentions_a_tick_holds_nothing(self):
        self.assertIsNone(self.read(BOLD_TICK, 'The newest (Mac tick) comment looks fine')['unreadable'])

    def test_the_next_readable_number_clears_it(self):
        u = self.read('**x (Mac tick)**\n- pace: Claude unknown', BOLD_TICK)
        self.assertEqual((u['usage']['percent'], u['unreadable']), (3, None))

    def test_cloud_max_still_ignores_usage(self):
        u = self.read('**x (Mac tick)**\n- pace: Claude unknown')
        dial = dict(g.parse_dial(BODY), mode='cloud max')
        self.assertTrue(g.decide(NOW, dial, u, 5, None, {}, 0)['fire'])

    def test_halt_and_resumed_still_work_beside_bold_numbers(self):
        halt = '**HALT (usage breaker: Claude)** · Claude 94% used, 88% of its week gone.'
        self.assertTrue(self.read(BOLD_TICK, halt)['halted'])
        self.assertEqual(self.read(BOLD_TICK, halt)['usage']['percent'], 94)
        self.assertFalse(self.read(halt, '**RESUMED (usage breaker: Claude)** · new week')['halted'])


class ParseDial(unittest.TestCase):
    def test_codex_groups_leave_the_claude_dial_unchanged(self):
        codex = '''**Codex workers**
- [x] 1
**Codex stop line** (Codex weekly usage; Codex holds 3 points below it)
- [x] 70%
- [x] 80%
**Codex finish by** (Codex follows its own window)
- [x] Sat 7 AM
- [x] Codex reset
'''
        # Check both orders so the new groups cannot shadow the Claude headings.
        for body in (codex + BODY, BODY.replace('---', codex + '\n---')):
            self.assertEqual(g.parse_dial(body), g.parse_dial(BODY))

    def test_reads_the_ticked_boxes(self):
        d = g.parse_dial(BODY)
        self.assertEqual((d['mode'], d['threads'], d['stop'], d['hours_early'], d['problems']),
                         ('paced', 3, 97, 19, []))

    def test_two_finish_by_ticks_take_the_later_deadline(self):
        d = g.parse_dial(BODY.replace('- [ ] Sat 7 AM', '- [x] Sat 7 AM'))
        self.assertEqual(d['hours_early'], 0)

    def test_no_finish_by_means_the_reset(self):
        self.assertEqual(g.parse_dial(BODY.replace('- [x] Fri noon', '- [ ] Fri noon'))['hours_early'], 0)

    def test_two_threads_ticked_takes_the_lower(self):
        d = g.parse_dial(BODY.replace('- [ ] 1', '- [x] 1'))
        self.assertEqual(d['threads'], 1)
        self.assertTrue(any('lowest' in p for p in d['problems']))

    def test_two_stop_lines_takes_the_lower(self):
        self.assertEqual(g.parse_dial(BODY.replace('- [ ] 80%', '- [x] 80%'))['stop'], 80)

    def test_empty_mode_reads_off(self):
        d = g.parse_dial(BODY.replace('- [x] Paced', '- [ ] Paced'))
        self.assertEqual(d['mode'], 'off')

    def test_off_wins_over_anything(self):
        self.assertEqual(g.parse_dial(BODY.replace('- [ ] Off', '- [X] Off'))['mode'], 'off')

    def test_paced_and_cloud_max_reads_paced(self):
        self.assertEqual(g.parse_dial(BODY.replace('- [ ] Cloud max', '- [x] Cloud max'))['mode'], 'paced')

    def test_refill_defaults_to_any_open_slot(self):
        self.assertIsNone(g.parse_dial(BODY)['refill_at'])
        self.assertIsNone(g.parse_dial(BODY.replace('**Refill when**', '**Something else**'))['refill_at'])

    def test_refill_threshold_reads_the_box(self):
        self.assertEqual(g.parse_dial(BODY.replace('- [ ] 1 thread left', '- [x] 1 thread left'))['refill_at'], 1)
        self.assertEqual(g.parse_dial(BODY.replace('- [ ] No threads left', '- [x] No threads left'))['refill_at'], 0)
        self.assertIsNone(g.parse_dial(BODY.replace('- [ ] Any slot', '- [x] Any slot'))['refill_at'])

    def test_two_refill_ticks_take_the_one_that_wakes_less(self):
        d = g.parse_dial(BODY.replace('- [ ] Any slot', '- [x] Any slot').replace('- [ ] 1 thread left', '- [x] 1 thread left'))
        self.assertEqual(d['refill_at'], 1)
        self.assertTrue(any('Refill' in p for p in d['problems']))

    def test_mangled_body_reads_off_and_does_not_crash(self):
        d = g.parse_dial('I accidentally deleted everything')
        self.assertEqual((d['mode'], d['threads']), ('off', 0))


class ParseUsage(unittest.TestCase):
    def test_latest_usage_and_breaker(self):
        comments = [tick(80, NOW - dt.timedelta(hours=4)),
                    {'body': '**HALT (usage breaker)** (Mac tick) at 81', 'author_association': 'OWNER', 'created_at': ts(NOW - dt.timedelta(hours=3))},
                    tick(82, NOW - dt.timedelta(hours=1))]
        u = g.parse_usage(comments)
        self.assertEqual(u['usage']['percent'], 82)
        self.assertTrue(u['halted'])
        comments.append({'body': '**RESUMED (usage breaker)** · (Mac tick, owner override)', 'author_association': 'OWNER', 'created_at': ts(NOW)})
        self.assertFalse(g.parse_usage(comments)['halted'])


class UsageBreakerPerProvider(unittest.TestCase):
    """Owner, 2026-10-09: a provider over its line halts only the work that runs on it."""

    def comments(self, *bodies):
        return [{'body': b, 'author_association': 'OWNER', 'created_at': ts(NOW - dt.timedelta(hours=len(bodies) - i))}
                for i, b in enumerate(bodies)]

    def advice_tick(self, advice):
        return (f'**02:16 CDT (Mac tick)** · next x\n- pace: Claude 80% used, 83% of the week gone '
                f'(3 under the line). Codex 85% used, 30% gone (far over its line).\n'
                f'- advice for dispatch: {advice}\n')

    def test_codex_halt_leaves_claude_running(self):
        u = g.parse_usage(self.comments(self.advice_tick('HALT (usage breaker: Codex): Codex tasks pause.')))
        self.assertFalse(u['halted'])
        self.assertEqual(u['halted_by'], ['codex'])
        self.assertTrue(g.decide(NOW, g.parse_dial(BODY), dict(u, usage={'percent': 82, 'at': NOW}),
                                 10, None, {}, 0)['fire'])

    def test_claude_halt_holds_claude(self):
        u = g.parse_usage(self.comments(self.advice_tick('HALT (usage breaker: Claude): no new threads.')))
        self.assertTrue(u['halted'])
        self.assertEqual(u['halted_by'], ['claude'])

    def test_both_named_then_one_resumed(self):
        u = g.parse_usage(self.comments(
            self.advice_tick('HALT (usage breaker: Claude, Codex): start nothing.'),
            '**RESUMED (usage breaker: Claude)** · under the line again'))
        self.assertFalse(u['halted'])
        self.assertEqual(u['halted_by'], ['codex'])

    def test_unscoped_resumed_clears_every_provider(self):
        u = g.parse_usage(self.comments(
            '**HALT (usage breaker: Claude, Codex)** (Mac tick) at 81',
            '**RESUMED (usage breaker)** · owner override'))
        self.assertEqual(u['halted_by'], [])

    def test_unscoped_halt_in_first_line_still_halts_claude(self):
        u = g.parse_usage(self.comments('**HALT (usage breaker)** (Mac tick) at 81'))
        self.assertTrue(u['halted'])
        self.assertEqual(u['halted_by'], ['claude', 'codex'])

    def test_unscoped_halt_in_advice_line_is_ignored(self):
        # The old tick wording; it can't tell which provider is over, so the gate leaves it.
        u = g.parse_usage(self.comments(self.advice_tick('HALT (usage breaker): start no new threads.')))
        self.assertFalse(u['halted'])

    def test_quoted_marker_in_a_plain_comment_is_ignored(self):
        u = g.parse_usage(self.comments('Please do not post HALT (usage breaker: Claude) yet'))
        self.assertFalse(u['halted'])

    def test_provider_names_ignore_case_and_spacing(self):
        u = g.parse_usage(self.comments('**HALT (usage breaker:  codex ,CLAUDE )** (Mac tick)'))
        self.assertEqual(u['halted_by'], ['claude', 'codex'])


class Decide(unittest.TestCase):
    def setUp(self):
        self.dial = g.parse_dial(BODY)
        self.usage = g.parse_usage([tick(82, NOW - dt.timedelta(minutes=30))])

    def decide(self, **kw):
        args = dict(now=NOW, dial=self.dial, usage_info=self.usage, ready_count=10, ack=None, state={}, active=0)
        args.update(kw)
        return g.decide(**args)

    def test_fires_when_allowed(self):
        self.assertTrue(self.decide()['fire'])

    def test_holds_three_points_below_the_stop_line(self):
        usage = g.parse_usage([tick(94, NOW - dt.timedelta(minutes=30))])
        r = self.decide(usage_info=usage)
        self.assertFalse(r['fire'])
        self.assertIn('hold line 94%', r['why'])

    def test_paced_waits_when_a_stale_report_estimates_past_the_hold_line(self):
        usage = g.parse_usage([tick(90, NOW - dt.timedelta(hours=4))])  # 98% once 8 points of burn are added
        r = self.decide(usage_info=usage)
        self.assertFalse(r['fire'])
        self.assertIn('estimated usage 98%', r['why'])

    def test_cloud_max_ignores_stale_usage(self):
        dial = g.parse_dial(BODY.replace('- [x] Paced', '- [ ] Paced').replace('- [ ] Cloud max', '- [x] Cloud max'))
        usage = g.parse_usage([tick(96, NOW - dt.timedelta(hours=9))])
        self.assertTrue(self.decide(dial=dial, usage_info=usage)['fire'])

    def test_one_fire_outstanding_until_acknowledged(self):
        state = {'last_fire': 'fire-20261001T1100Z', 'last_fire_at': ts(NOW - dt.timedelta(hours=2))}
        self.assertFalse(self.decide(state=state, active=1)['fire'])
        ack = {'fire': 'fire-20261001T1100Z', 'running': 2, 'at': NOW, 'id': 1}
        self.assertTrue(self.decide(state=state, ack=ack, active=1)['fire'])

    def test_unacknowledged_fire_is_retried_after_three_hours(self):
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(NOW - dt.timedelta(hours=4))}
        self.assertTrue(self.decide(state=state, active=1)['fire'])
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(NOW - dt.timedelta(hours=2))}
        self.assertFalse(self.decide(state=state, active=1)['fire'])

    def test_a_claim_after_the_fire_counts_as_acknowledged(self):
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(NOW - dt.timedelta(hours=2))}
        ack = {'fire': 'fire-x', 'running': None, 'started': 3, 'at': NOW, 'id': None, 'via': 'claims'}
        self.assertTrue(self.decide(state=state, ack=ack)['fire'])

    def test_wake_ups_are_at_least_15_minutes_apart(self):
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(NOW - dt.timedelta(minutes=10))}
        ack = {'fire': 'fire-x', 'running': None, 'at': NOW, 'id': 1}
        self.assertFalse(self.decide(state=state, ack=ack, active=1)['fire'])
        state['last_fire_at'] = ts(NOW - dt.timedelta(minutes=16))
        self.assertTrue(self.decide(state=state, ack=ack, active=1)['fire'])

    def test_full_slots_wait_for_the_three_hour_fallback(self):
        ack = {'fire': 'fire-x', 'running': None, 'at': NOW, 'id': 1}
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(NOW - dt.timedelta(hours=2))}
        r = self.decide(state=state, ack=ack, active=3)
        self.assertFalse(r['fire'])
        self.assertIn('3 of 3', r['why'])
        state['last_fire_at'] = ts(NOW - dt.timedelta(hours=3, minutes=1))
        self.assertTrue(self.decide(state=state, ack=ack, active=3)['fire'])

    def test_fires_as_soon_as_a_slot_opens(self):
        ack = {'fire': 'fire-x', 'running': None, 'at': NOW, 'id': 1}
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(NOW - dt.timedelta(minutes=20))}
        self.assertTrue(self.decide(state=state, ack=ack, active=2)['fire'])

    def test_refill_threshold_holds_until_active_threads_fall_to_it(self):
        dial = g.parse_dial(BODY.replace('- [ ] 1 thread left', '- [x] 1 thread left'))
        ack = {'fire': 'fire-x', 'running': None, 'at': NOW, 'id': 1}
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(NOW - dt.timedelta(minutes=40))}
        r = self.decide(dial=dial, state=state, ack=ack, active=2)
        self.assertFalse(r['fire'])
        self.assertIn('1 thread', r['why'])
        self.assertTrue(self.decide(dial=dial, state=state, ack=ack, active=1)['fire'])

    def test_no_threads_left_waits_for_zero(self):
        dial = g.parse_dial(BODY.replace('- [ ] No threads left', '- [x] No threads left'))
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(NOW - dt.timedelta(minutes=40))}
        ack = {'fire': 'fire-x', 'running': None, 'at': NOW, 'id': 1}
        self.assertFalse(self.decide(dial=dial, state=state, ack=ack, active=1)['fire'])
        self.assertTrue(self.decide(dial=dial, state=state, ack=ack, active=0)['fire'])

    def test_a_threshold_at_or_above_the_maximum_means_any_open_slot(self):
        dial = dict(g.parse_dial(BODY), threads=1, refill_at=1)
        self.assertFalse(self.decide(dial=dial, active=1, state={'last_fire_at': ts(NOW - dt.timedelta(hours=1))})['fire'])
        self.assertTrue(self.decide(dial=dial, active=0)['fire'])

    def test_trend_line_runs_from_week_start_to_the_stop_line(self):
        # Week: Sat 2026-09-26 11:00Z to Sat 10-03 11:00Z; Fri noon EDT = 19 h early = Fri 16:00Z.
        self.assertAlmostEqual(g.trend_line(dt.datetime(2026, 10, 2, 16, 0, tzinfo=dt.timezone.utc), 97, 19), 97)
        self.assertAlmostEqual(g.trend_line(dt.datetime(2026, 9, 26, 11, 0, tzinfo=dt.timezone.utc), 97, 19), 0)
        self.assertAlmostEqual(g.trend_line(NOW, 97, 19), 97 * 122 / 149, places=3)

    def test_paced_holds_when_far_ahead_of_trend(self):
        dial = g.parse_dial(BODY.replace('- [x] Fri noon', '- [ ] Fri noon'))  # finish at the reset: line ~70% now
        r = self.decide(dial=dial)  # usage 82% is 12 points ahead
        self.assertFalse(r['fire'])
        self.assertIn('ahead of the trend', r['why'])

    def test_paced_fires_eight_points_ahead_of_trend(self):
        # 2026-10-19: the worker held all evening at 44% against a 36% line while the breaker allowed 10.
        dial = g.parse_dial(BODY.replace('- [x] Fri noon', '- [ ] Fri noon'))  # finish at the reset: line ~70% now
        usage = g.parse_usage([tick(78, NOW - dt.timedelta(minutes=30))])
        self.assertTrue(self.decide(dial=dial, usage_info=usage)['fire'])

    def test_paced_fires_when_within_slack_of_trend(self):
        self.assertTrue(self.decide()['fire'])  # Fri noon: line ~79%, usage 82%

    def test_empty_ready_queue_does_nothing(self):
        self.assertFalse(self.decide(ready_count=0)['fire'])

    def test_halt_holds_paced(self):
        usage = dict(self.usage, halted=True)
        self.assertFalse(self.decide(usage_info=usage)['fire'])


def claim(title, issue, at):
    return {'body': f'Claimed by project thread "{title}" at {at:%Y-%m-%d %H:%M} UTC. Likely files: x.',
            'author_association': 'OWNER', 'created_at': ts(at), 'issue_url': f'https://api.github.com/repos/o/r/issues/{issue}'}


def stop(title, issue, at):
    return {'body': f'Thread "{title}" stopping: PR #900 armed · context near 250k',
            'author_association': 'OWNER', 'created_at': ts(at), 'issue_url': f'https://api.github.com/repos/o/r/issues/{issue}'}


def comment(issue, at, body='Progress: tests written.'):
    return {'body': body, 'author_association': 'OWNER', 'created_at': ts(at), 'issue_url': f'https://api.github.com/repos/o/r/issues/{issue}'}


def push(branch, at):
    return {'type': 'PushEvent', 'author_association': 'OWNER', 'created_at': ts(at), 'payload': {'ref': f'refs/heads/{branch}'}}


def ago(**kw):
    return NOW - dt.timedelta(**kw)


def by_stranger(item):
    return dict(item, author_association='NONE', user={'login': 'mallory'})


UTC = dt.timezone.utc
# The Dial on the night of 2026-11-05/06: Paced, 3 threads, stop line 97%, finish at the reset.
NIGHT_DIAL = g.parse_dial(BODY.replace('- [x] Fri noon', '- [ ] Fri noon').replace('- [ ] Sat 7 AM', '- [x] Sat 7 AM'))
LAST_REPORT = dt.datetime(2026, 11, 6, 2, 17, 30, tzinfo=UTC)   # 69%, then the lid closed
LAST_FIRE = dt.datetime(2026, 11, 6, 3, 47, tzinfo=UTC)         # fire-20261106T0347Z
MAC_BACK = dt.datetime(2026, 11, 6, 16, 16, tzinfo=UTC)         # the next report


def night_ticks():
    """The gate's 15-minute timer from the tick after the last fire to the Mac coming back."""
    at = LAST_FIRE + dt.timedelta(minutes=15)
    while at < MAC_BACK:
        yield at
        at += dt.timedelta(minutes=15)


def night_active(at):
    """1 of 3 threads until 04:47Z, then none: the status comment's own log, with no thread answering."""
    return 1 if at < dt.datetime(2026, 11, 6, 4, 47, tzinfo=UTC) else 0


class NightOfNovember5(unittest.TestCase):
    """Replays 2026-11-05/06 (#3518): 0 or 1 of 3 threads, 11 ready, usage far behind the trend, the Mac asleep."""

    usage = g.parse_usage([tick(69, LAST_REPORT)])

    def replay(self, answered=False):
        state = {'last_fire': 'fire-20261106T0347Z', 'last_fire_at': ts(LAST_FIRE), 'unanswered': 0}
        fires, holds = [], []
        for at in night_ticks():
            ack = {'fire': state['last_fire'], 'running': None, 'at': at, 'id': None} if answered else None
            d = g.decide(at, NIGHT_DIAL, self.usage, 11, ack, state, night_active(at))
            if d['hold']:
                holds.append(at)
            if d['fire']:
                fires.append(at)
                g.record_fire(state, f"fire-{at:%Y%m%dT%H%MZ}", at, ack)
        return fires, holds

    def test_the_new_rule_keeps_firing_through_the_old_hold(self):
        fires, holds = self.replay(answered=True)
        old_hold_starts = dt.datetime(2026, 11, 6, 5, 32, tzinfo=UTC)
        self.assertGreater(sum(at >= old_hold_starts for at in fires), 30)
        self.assertEqual(holds[0], dt.datetime(2026, 11, 6, 15, 2, tzinfo=UTC))  # the estimate reaches 94%

    def test_with_nothing_answering_it_retries_a_few_times_not_every_tick(self):
        fires, _ = self.replay(answered=False)
        expected = [(4, 47), (5, 47), (7, 47), (10, 47), (13, 47)]   # empty at 04:47, then 1, 2, 3, 3 hours apart
        self.assertEqual([(at.hour, at.minute) for at in fires], expected)

    def test_the_estimate_is_on_the_status_line(self):
        at = dt.datetime(2026, 11, 6, 9, 2, tzinfo=UTC)
        decision = g.decide(at, NIGHT_DIAL, self.usage, 11, None, {}, 0)
        self.assertTrue(decision['fire'])  # 82% estimated is inside the trend, so the gate wakes the project
        self.assertIn('Waking the project: 0 of 3 threads are active.', g.status_text(at, NIGHT_DIAL, self.usage, 11, None, {}, decision, []))
        text = g.status_text(at, NIGHT_DIAL, self.usage, 11, None, {}, decision, [])
        self.assertIn('Usage: about 82%, an estimate', text)
        self.assertIn('69%', text)
        self.assertIn('plus 2 points an hour', text)
        self.assertIn('estimated usage is', text)


class StaleUsage(unittest.TestCase):
    AT = dt.datetime(2026, 11, 4, 12, 0, tzinfo=UTC)     # a Wednesday; the trend is about 56% by then

    def decide_at(self, percent, age_hours, at=None, **kw):
        at = at or self.AT
        usage = g.parse_usage([tick(percent, at - dt.timedelta(hours=age_hours))])
        return g.decide(at, NIGHT_DIAL, usage, 11, None, {}, 0, **kw)

    def test_a_stale_reading_near_the_stop_line_still_holds(self):
        late = dt.datetime(2026, 11, 7, 2, 0, tzinfo=UTC)  # trend near 92%, so only the hold line can stop it
        r = self.decide_at(89, 3.25, at=late)              # 95.5% estimated
        self.assertFalse(r['fire'])
        self.assertIn('has reached the hold line 94%', r['why'])
        self.assertIn('estimated usage', r['why'])

    def test_a_stale_reading_that_runs_too_far_ahead_of_the_trend_holds(self):
        r = self.decide_at(52, 8)                          # 68% estimated, past the 56% trend plus 10
        self.assertFalse(r['fire'])
        self.assertIn('ahead of the trend', r['why'])

    def test_an_on_time_report_reads_at_face_value_as_before(self):
        # 93% at 2 hours old would be 97% with the burn added. A Mac that is awake holds no earlier than it did.
        late = dt.datetime(2026, 11, 7, 2, 0, tzinfo=UTC)
        self.assertTrue(self.decide_at(93, 2, at=late)['fire'])
        self.assertFalse(g.usage_estimate(late, g.parse_usage([tick(93, late)])['usage'])['estimated'])

    def test_no_report_at_all_keeps_holding(self):
        r = g.decide(self.AT, NIGHT_DIAL, g.parse_usage([]), 11, None, {}, 0)
        self.assertFalse(r['fire'])
        self.assertIn('no usage report', r['why'])

    def test_a_halt_still_holds_however_old_the_report(self):
        comments = [{'body': '**HALT (usage breaker: Claude)** · over', 'author_association': 'OWNER',
                     'created_at': ts(self.AT - dt.timedelta(hours=20))}, tick(40, self.AT - dt.timedelta(hours=20))]
        self.assertFalse(g.decide(self.AT, NIGHT_DIAL, g.parse_usage(comments), 11, None, {}, 0)['fire'])

    def test_a_report_from_before_the_reset_does_not_carry_over(self):
        sat = dt.datetime(2026, 11, 7, 13, 0, tzinfo=UTC)  # 2 hours into the new week
        report = dt.datetime(2026, 11, 7, 10, 30, tzinfo=UTC)
        est = g.usage_estimate(sat, {'percent': 96, 'at': report})
        self.assertEqual(est['percent'], 4)                # 2 hours from 0% at the reset
        self.assertTrue(est['last_week'])
        self.assertTrue(g.decide(sat, NIGHT_DIAL, g.parse_usage([tick(96, report)]), 11, None, {}, 0)['fire'])


class EmptyRetry(unittest.TestCase):
    AT = dt.datetime(2026, 11, 4, 12, 0, tzinfo=UTC)

    def decide_at(self, active, minutes_ago, unanswered=0, threads_box=3):
        dial = dict(NIGHT_DIAL, threads=threads_box)
        usage = g.parse_usage([tick(40, self.AT - dt.timedelta(minutes=30))])
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(self.AT - dt.timedelta(minutes=minutes_ago)),
                 'unanswered': unanswered}
        return g.decide(self.AT, dial, usage, 11, None, state, active)

    def test_no_thread_active_retries_after_30_minutes(self):
        self.assertFalse(self.decide_at(0, 29)['fire'])
        r = self.decide_at(0, 30)
        self.assertTrue(r['fire'])
        self.assertIn('retry', r['why'])

    def test_a_thread_active_keeps_the_three_hour_wait(self):
        self.assertFalse(self.decide_at(1, 179)['fire'])
        self.assertTrue(self.decide_at(1, 180)['fire'])

    def test_the_retry_backs_off_to_the_three_hour_wait(self):
        for missed, minutes in ((1, 60), (2, 120), (3, 180), (50, 180)):
            self.assertFalse(self.decide_at(0, minutes - 1, unanswered=missed)['fire'], missed)
            self.assertTrue(self.decide_at(0, minutes, unanswered=missed)['fire'], missed)

    def test_a_retry_cannot_fire_past_a_full_dial(self):
        # A retry needs 0 active. With every slot full an unanswered fire still waits for the 3-hour fallback.
        for threads_box in (1, 3):
            self.assertFalse(self.decide_at(threads_box, 60, threads_box=threads_box)['fire'])

    def test_the_payload_of_a_retry_states_the_slots_and_the_empty_count(self):
        text = g.fire_text('fire-x', 3, [])
        self.assertIn('allows up to 3 Claude threads', text)
        self.assertIn('0 Claude threads look active', text)

    def test_an_answer_resets_the_back_off(self):
        at = self.AT
        state = {'last_fire': 'fire-a', 'last_fire_at': ts(at), 'unanswered': 3}
        g.record_fire(state, 'fire-b', at, {'fire': 'fire-a'})
        self.assertEqual(state['unanswered'], 0)
        g.record_fire(state, 'fire-c', at, None)
        self.assertEqual(state['unanswered'], 1)
        g.record_fire(state, 'fire-d', at, {'fire': 'fire-a'})   # an answer to an older fire doesn't count
        self.assertEqual(state['unanswered'], 2)

    def test_the_first_fire_ever_counts_nothing_as_missed(self):
        state = {}
        g.record_fire(state, 'fire-a', self.AT, None)
        self.assertEqual(state['unanswered'], 0)


class ReadsTheNewestReport(unittest.TestCase):
    """main() against a fake GitHub that honours `since`, as the real one does."""

    def run_gate(self, now, comments):
        def since_of(path):
            return g.parse_time(path.split('since=')[1].split('&')[0])

        def pages(path, token, max_pages=20):
            if '/issues/337/comments' in path:
                return [c for c in comments if g.parse_time(c['created_at']) >= since_of(path)]
            return []

        def one(method, path, token, body=None):
            if path.endswith('issues/589'):
                return {'body': BODY}
            if path.startswith('search/'):
                return {'total_count': 10}
            return []

        out = io.StringIO()
        with mock.patch.object(g, 'gh', one), mock.patch.object(g, 'gh_pages', pages), \
                mock.patch.object(g, 'load_state', lambda: {}), mock.patch.dict('os.environ', {'SM_DIAL_GITHUB_TOKEN': 'x'}), \
                contextlib.redirect_stdout(out):
            g.main(['--dry-run'], now=now)
        return out.getvalue()

    def test_the_last_report_is_still_read_after_twelve_hours(self):
        # On 2026-11-06 at 14:18Z the status became "no usage report from the Mac found": 12 hours after 02:17Z.
        text = self.run_gate(dt.datetime(2026, 11, 6, 14, 18, tzinfo=UTC), [tick(69, LAST_REPORT)])
        self.assertIn('an estimate', text)
        self.assertNotIn('no usage report', text)

    def test_a_halt_older_than_twelve_hours_still_holds(self):
        # 2026-10-18: a HALT stood 16 hours before its RESUMED. The 12-hour read would have forgotten it.
        now = dt.datetime(2026, 10, 19, 15, 0, tzinfo=UTC)
        halt = {'body': '**HALT (usage breaker)**', 'author_association': 'MEMBER', 'created_at': '2026-10-18T23:15:02Z'}
        text = self.run_gate(now, [halt, tick(40, now - dt.timedelta(hours=1))])
        self.assertIn('Holding: the Mac tick says HALT', text)

    def test_nothing_in_the_window_keeps_holding(self):
        now = dt.datetime(2026, 11, 6, 14, 18, tzinfo=UTC)
        text = self.run_gate(now, [tick(69, now - dt.timedelta(days=9))])
        self.assertIn('no usage report', text)


def row(number, *labels, body=None, pr=False):
    out = {'number': number, 'labels': [{'name': n} for n in labels], 'body': body}
    return dict(out, pull_request={}) if pr else out


class WaitingOnARun(unittest.TestCase):
    """#6999: a thread waiting on a hosted run says nothing on GitHub for hours."""

    def at(self, clock):
        return g.parse_time(f'2026-12-{clock}:00Z')

    def state(self, comments, now, held=frozenset(), commits=None):
        [t] = g.parse_threads(comments, [], now, held, (commits or {}).get)
        return t['state']

    def test_the_6910_thread_still_counts_at_00_47(self):
        claimed = [claim('Fix player hang at largest text', 6910, self.at('24T21:04'))]
        self.assertEqual(self.state(claimed, self.at('25T00:47'), {6910}), 'active')

    def test_a_dead_thread_frees_its_slot_after_six_hours(self):
        claimed = [claim('A', 6910, self.at('24T21:04'))]
        self.assertEqual(self.state(claimed, self.at('25T03:05'), {6910}), 'quiet')

    def test_commits_on_the_claimed_branch_count(self):
        # #5360 on 2026-12-26: claimed 12:22, no comments, its last commit before the wait 18:27.
        note = claim('Stop queue row going blank', 5360, self.at('26T12:22'))
        note['body'] = 'Claimed by project thread "Stop queue row going blank"\nBranch: claude/project-thread-n4wbhz'
        commits = {'claude/project-thread-n4wbhz': '2026-12-26T18:27:09Z'}
        self.assertEqual(self.state([note], self.at('26T21:20'), {5360}, commits), 'active')
        self.assertEqual(self.state([note], self.at('26T21:20'), {5360}), 'quiet')

    def test_only_a_claude_branch_line_is_read(self):
        for line, want in [('Branch: claude/project-thread-ab1', 'claude/project-thread-ab1'),
                           ('Branch: `claude/topic-1`', 'claude/topic-1'), ('**Branch:** main', None),
                           ('Branch: claude/../../x', None), ('The Branch: claude/x is mine', None),
                           ('Branch: claude/x\r', 'claude/x'), ('**Branch:** `claude/x`', 'claude/x')]:
            with self.subTest(line=line):
                [t] = g.parse_threads([comment(1, ago(minutes=5), f'Claimed by project thread "A"\n{line}')], [], NOW)
                self.assertEqual(t['branch'], want)

    def test_an_earlier_claimer_of_the_issue_gets_no_longer_limit(self):
        threads = g.parse_threads([claim('A', 1, ago(hours=4)), claim('B', 1, ago(hours=3))], [], NOW, {1})
        self.assertEqual({t['title']: t['state'] for t in threads}, {'A': 'quiet', 'B': 'active'})

    def test_a_later_claimer_that_stopped_hands_the_limit_back(self):
        threads = g.parse_threads([claim('A', 1, ago(hours=3)), claim('B', 1, ago(hours=2, minutes=59)),
                                   stop('B', 1, ago(hours=2, minutes=58))], [], NOW, {1})
        self.assertEqual({t['title']: t['state'] for t in threads}, {'A': 'active', 'B': 'stopped'})

    def test_what_is_held(self):
        rows = [row(1, 'in-progress'), row(2, 'in-progress', 'needs-owner'), row(3, 'in-progress'),
                row(4, 'in-progress'), row(5, 'ready'), row(6, 'in-progress', pr=True),
                row(7, 'needs-owner-tap', body='Part of #3. Part of #9, #4.', pr=True)]
        self.assertEqual(g.held_issues(rows), {1})

    def test_the_gate_reads_the_labels_and_the_branch(self):
        now = self.at('26T21:20')
        note = claim('Stop queue row going blank', 5360, self.at('26T12:22'))
        note['body'] += '\nBranch: claude/project-thread-n4wbhz'

        def pages(path, token, max_pages=20):
            if 'labels=in-progress' in path:
                return [row(5360, 'in-progress')]
            return [note] if '/issues/comments?' in path else []

        def one(method, path, token, body=None):
            if path.endswith('issues/589'):
                return {'body': BODY}
            if path.startswith('search/'):
                return {'total_count': 10}
            if 'matching-refs' in path:
                return [{'ref': 'refs/heads/claude/project-thread-n4wbhz', 'object': {'sha': 'abc'}}]
            if path.endswith('commits/abc'):
                return {'commit': {'committer': {'date': '2026-12-26T18:27:09Z'}}}
            return []

        out = io.StringIO()
        with mock.patch.object(g, 'gh', one), mock.patch.object(g, 'gh_pages', pages), \
                mock.patch.object(g, 'load_state', lambda: {}), mock.patch.dict('os.environ', {'SM_DIAL_GITHUB_TOKEN': 'x'}), \
                contextlib.redirect_stdout(out):
            g.main(['--dry-run'], now=now)
        self.assertIn('"Stop queue row going blank" on #5360', out.getvalue())


class Strangers(unittest.TestCase):
    """#1822: anyone can comment once the repo is public, so only trusted authors move the gate."""

    def test_a_strangers_halt_does_not_halt_the_project(self):
        halt = by_stranger({'body': '**HALT (usage breaker)** (Mac tick) at 99', 'created_at': ts(NOW)})
        self.assertFalse(g.parse_usage([tick(10, NOW - dt.timedelta(hours=1)), halt])['halted'])
        self.assertTrue(g.parse_usage([dict(halt, **{'author_association': 'OWNER', 'user': {'login': 'uncomposed'}})])['halted'])

    def test_a_strangers_usage_figure_is_not_the_macs(self):
        forged = by_stranger(tick(99, NOW))
        info = g.parse_usage([tick(10, NOW - dt.timedelta(hours=1)), forged])
        self.assertEqual(info['usage']['percent'], 10)

    def test_a_strangers_resume_does_not_lift_a_halt(self):
        halt = {'body': '**HALT (usage breaker)** (Mac tick) at 81', 'author_association': 'OWNER', 'created_at': ts(NOW - dt.timedelta(hours=1))}
        resume = by_stranger({'body': '**RESUMED (usage breaker)** · (Mac tick)', 'created_at': ts(NOW)})
        self.assertTrue(g.parse_usage([halt, resume])['halted'])

    def test_a_strangers_claim_note_is_not_a_thread(self):
        forged = by_stranger(claim('Fake thread', 592, ago(minutes=5)))
        self.assertEqual(g.parse_threads([forged], [], NOW), [])

    def test_a_strangers_comment_naming_a_thread_is_not_a_sign_of_life(self):
        old = claim('A', 592, ago(hours=3))
        named = by_stranger(comment(592, ago(minutes=1), body='"A" is great'))
        thread = g.parse_threads([old, named], [], NOW)[0]
        self.assertEqual(thread['state'], 'quiet')

    def test_a_strangers_stop_note_does_not_end_a_thread(self):
        thread = g.parse_threads([claim('A', 592, ago(minutes=30)), by_stranger(stop('A', 592, ago(minutes=5)))], [], NOW)[0]
        self.assertEqual(thread['state'], 'active')

    def test_a_strangers_acknowledgement_is_not_the_coordinators(self):
        forged = by_stranger({'body': g.ACK_MARK + '\nAck fire-20261001T1200Z · running 3', 'created_at': ts(NOW), 'id': 5})
        self.assertIsNone(g.parse_ack([forged]))


class Threads(unittest.TestCase):
    def by_title(self, comments, events=()):
        return {t['title']: t for t in g.parse_threads(comments, list(events), NOW)}

    def test_a_fresh_claim_is_active(self):
        t = self.by_title([claim('A', 592, ago(minutes=30))])['A']
        self.assertEqual((t['state'], t['issues']), ('active', [592]))

    def test_a_stop_note_ends_the_thread(self):
        t = self.by_title([claim('A', 592, ago(minutes=50)), stop('A', 592, ago(minutes=5))])['A']
        self.assertEqual(t['state'], 'stopped')
        self.assertIn('context near 250k', t['stop_text'])

    def test_a_claim_after_a_stop_note_is_active_again(self):
        t = self.by_title([claim('A', 1, ago(hours=1)), stop('A', 1, ago(minutes=40)),
                           claim('A', 2, ago(minutes=30))])['A']
        self.assertEqual((t['state'], t['issues']), ('active', [2]))

    def test_a_thread_with_no_stop_note_goes_stale_after_two_hours(self):
        t = self.by_title([claim('A', 470, ago(hours=2, minutes=5))])['A']
        self.assertEqual(t['state'], 'quiet')

    def test_a_comment_naming_the_thread_keeps_it_active(self):
        t = self.by_title([claim('A', 470, ago(hours=3)),
                           comment(593, ago(minutes=90), 'Handed to the Mac finisher by project thread "A".')])['A']
        self.assertEqual(t['state'], 'active')

    def test_someone_elses_comment_on_the_issue_does_not_count(self):
        # 2026-10-01: the owner's phone-check results landed on many claimed issues at once.
        t = self.by_title([claim('A', 470, ago(hours=3)), comment(470, ago(minutes=30), '**Owner phone check: PASS.**')])['A']
        self.assertEqual(t['state'], 'quiet')

    def test_a_push_for_an_earlier_issue_does_not_count(self):
        # Its earlier PR is armed; the Mac finisher or the lane may push there without the thread.
        t = self.by_title([claim('A', 331, ago(hours=4)), claim('A', 592, ago(hours=3))],
                          [push('ws/331-anchors', ago(minutes=20))])['A']
        self.assertEqual((t['state'], t['issues']), ('quiet', [331, 592]))

    def test_a_push_to_the_issue_branch_keeps_it_active(self):
        t = self.by_title([claim('A', 470, ago(hours=3))], [push('ws/470-podcast-gaps', ago(minutes=20))])['A']
        self.assertEqual(t['state'], 'active')
        self.assertEqual(t['last_seen'], ago(minutes=20))

    def test_a_push_to_another_issue_does_not_count(self):
        t = self.by_title([claim('A', 470, ago(hours=3))], [push('ws/4700-other', ago(minutes=20)),
                                                            push('ws/47-other', ago(minutes=20))])['A']
        self.assertEqual(t['state'], 'quiet')

    def test_quoted_formats_inside_other_text_are_not_claims(self):
        body = '- Threads post fixed-format notes: `Claimed by project thread "<title>"` and `Thread "<title>" stopping:`'
        self.assertEqual(g.parse_threads([comment(337, ago(minutes=5), body)], [], NOW), [])

    def test_bold_or_indented_claims_still_count(self):
        t = self.by_title([comment(5, ago(minutes=5), '**Claimed by project thread "B"** at 13:00 UTC.')])
        self.assertIn('B', t)

    def test_claims_after_a_fire_acknowledge_it(self):
        threads = g.parse_threads([claim('A', 1, ago(hours=2)), claim('B', 2, ago(minutes=40)),
                                   claim('C', 3, ago(minutes=10))], [], NOW)
        self.assertEqual(g.claims_since(threads, ago(hours=1)), 2)


class Durations(unittest.TestCase):
    def test_runs_last_from_first_claim_to_stop_note_or_last_sign_of_life(self):
        threads = g.parse_threads([claim('A', 1, ago(hours=5)), claim('A', 2, ago(hours=4)), stop('A', 2, ago(hours=3)),
                                   claim('B', 3, ago(hours=8)), claim('C', 4, ago(minutes=30))], [], NOW)
        runs = {r['title']: r for r in g.finished_runs(threads, NOW)}
        self.assertEqual(runs['A']['minutes'], 120)
        self.assertEqual(runs['A']['how'], 'stop note')
        self.assertEqual(runs['B']['minutes'], 0)       # quiet: claimed, then nothing
        self.assertEqual(runs['B']['how'], 'went quiet')
        self.assertNotIn('C', runs)                      # still running

    def test_status_reports_the_median_run(self):
        threads = g.parse_threads([claim('A', 1, ago(hours=5)), stop('A', 1, ago(hours=4)),
                                   claim('B', 2, ago(hours=3)), stop('B', 2, ago(hours=1))], [], NOW)
        dial = g.parse_dial(BODY)
        usage = g.parse_usage([tick(82, ago(minutes=30))])
        decision = g.decide(NOW, dial, usage, 10, None, {}, 0)
        text = g.status_text(NOW, dial, usage, 10, None, {}, decision, threads)
        self.assertIn('Thread runs ended in the last 24 h: 2 with a stop note, median 90 min', text)


class StatusBreaker(unittest.TestCase):
    def status(self, halt):
        dial = g.parse_dial(BODY)
        usage = g.parse_usage([tick(82, NOW - dt.timedelta(minutes=30)),
                               {'body': f'**{halt}** (Mac tick)', 'author_association': 'OWNER', 'created_at': ts(NOW)}])
        decision = g.decide(NOW, dial, usage, 10, None, {}, 0)
        return g.status_text(NOW, dial, usage, 10, None, {}, decision, [])

    def test_codex_halt_is_named_and_does_not_hold(self):
        text = self.status('HALT (usage breaker: Codex)')
        self.assertIn('Usage breaker: Codex halted (not Claude, so this gate is unaffected)', text)

    def test_claude_halt_is_named_and_holds(self):
        text = self.status('HALT (usage breaker: Claude)')
        self.assertIn('Usage breaker: Claude halted (Claude, so this gate holds)', text)
        self.assertIn('HALT (usage breaker: Claude)', text)


class CloudMaxIgnoresBreaker(unittest.TestCase):
    """2026-11-21: the owner set Cloud max for the week; the Mac tick still posted HALT (U > E + 10) and every
    reader of the HALT stopped. Cloud max is the Dial's "ignore usage", so a HALT holds nothing under it."""
    CLOUD = BODY.replace('- [x] Paced', '- [ ] Paced').replace('- [ ] Cloud max', '- [x] Cloud max')

    def usage(self):
        return g.parse_usage([tick(15, NOW - dt.timedelta(minutes=30)),
                              {'body': '**HALT (usage breaker)**\n- U = 15%', 'author_association': 'OWNER', 'created_at': ts(NOW)}])

    def test_breaker_holds_only_outside_cloud_max(self):
        usage = self.usage()
        self.assertTrue(usage['halted'])
        self.assertFalse(g.breaker_holds(g.parse_dial(self.CLOUD), usage))
        self.assertTrue(g.breaker_holds(g.parse_dial(BODY), usage))   # Paced still holds
        off = BODY.replace('- [x] Paced', '- [ ] Paced').replace('- [ ] Off', '- [x] Off')
        self.assertTrue(g.breaker_holds(g.parse_dial(off), usage))
        self.assertFalse(g.breaker_holds(g.parse_dial(BODY), {'halted': False}))

    def test_status_says_the_halt_is_ignored_not_that_the_gate_holds(self):
        dial, usage = g.parse_dial(self.CLOUD), self.usage()
        decision = g.decide(NOW, dial, usage, 10, None, {}, 0)
        text = g.status_text(NOW, dial, usage, 10, None, {}, decision, [])
        self.assertTrue(decision['fire'])
        self.assertIn('Cloud max ignores usage, so this gate is unaffected', text)
        self.assertNotIn('so this gate holds', text)


class ParseDialCommand(unittest.TestCase):
    """The Mac tick reads the Mode with `--parse-dial` (#4865), so it halts Claude only when the gate's own parse says
    Paced. It runs with no token and no network: the tick pipes in the #589 body."""

    def run_main(self, body):
        out, err = io.StringIO(), io.StringIO()
        with mock.patch.object(sys, 'stdin', io.StringIO(body)), contextlib.redirect_stdout(out), \
                contextlib.redirect_stderr(err), \
                mock.patch.object(g, 'gh', side_effect=AssertionError('no network')), \
                mock.patch.dict('os.environ', {'SM_DIAL_GITHUB_TOKEN': ''}):
            code = g.main(['--parse-dial'])
        return code, out.getvalue()

    def test_prints_the_gate_parse_of_each_mode(self):
        cloud = CloudMaxIgnoresBreaker.CLOUD
        off = BODY.replace('- [x] Paced', '- [ ] Paced').replace('- [ ] Off', '- [x] Off')
        for body, mode in ((BODY, 'paced'), (cloud, 'cloud max'), (off, 'off'), ('mangled', 'off')):
            code, out = self.run_main(body)
            self.assertEqual(code, 0)
            self.assertEqual(json.loads(out), g.parse_dial(body))
            self.assertEqual(json.loads(out)['mode'], mode)

    def test_an_empty_body_fails_instead_of_reading_off(self):
        # `gh issue view` failing in a pipe hands the parser nothing, and zsh has no pipefail. Reading that as Off
        # would let the tick skip a HALT under a Paced Dial, so it fails and the tick falls back to the gate's line.
        for body in ('', ' \n'):
            self.assertEqual(self.run_main(body), (1, ''))


class Status(unittest.TestCase):
    def test_lists_active_threads_by_title_and_quiet_ones_separately(self):
        threads = g.parse_threads([claim('Podcast anchors', 592, ago(minutes=30)),
                                   claim('Zotero export', 588, ago(hours=2, minutes=30)),
                                   claim('Old one', 100, ago(hours=30))], [], NOW)
        dial = g.parse_dial(BODY)
        usage = g.parse_usage([tick(82, ago(minutes=30))])
        decision = g.decide(NOW, dial, usage, 10, None, {}, g.active_count(threads))
        text = g.status_text(NOW, dial, usage, 10, None, {}, decision, threads)
        self.assertIn('Active threads: 1 of 3', text)
        self.assertIn('"Podcast anchors" on #592', text)
        self.assertIn('Gone quiet with no stop note', text)
        self.assertIn('"Zotero export"', text)
        self.assertNotIn('Old one', text)  # quiet for more than 6 hours: dropped


class QuotedTitles(unittest.TestCase):
    """#6920: a title with quote marks of its own was cut at the first one (`Keep \\`)."""
    TITLES = ('Plain title', 'Keep "Open in app" working', 'Keep "Open"', '"Skip" does nothing',
              'Fix "(none)" row', 'Rename "A" and "B"')

    def test_the_whole_title_is_read_from_both_notes(self):
        for title in self.TITLES:
            for written in (title, title.replace('"', '\\"')):   # some notes arrive with escaped quotes
                with self.subTest(written=written):
                    threads = g.parse_threads([claim(written, 7, ago(minutes=40))], [], NOW)
                    self.assertEqual([(t['title'], t['state']) for t in threads], [(title, 'active')])
                    threads = g.parse_threads([claim(written, 7, ago(minutes=40)), stop(written, 7, ago(minutes=5))],
                                              [], NOW)
                    self.assertEqual([(t['title'], t['state']) for t in threads], [(title, 'stopped')])

    def test_text_after_the_closing_quote_is_not_part_of_the_title(self):
        for tail in ('', '.', '.**', ' (design re-check: the "12-22" Design)', ' at 13:00 UTC. Likely "x".',
                     ': no Mac finisher', ', and closing: done', ' together with #5721', ' for a design pass',
                     ' for "B".', ', in PR #5635', ' — Likely files'):
            for first in (f'Claimed by project thread "A"{tail}', f'**Claimed by project thread "A"**{tail}'):
                with self.subTest(body=first):
                    threads = g.parse_threads([comment(7, ago(minutes=5), first)], [], NOW)
                    self.assertEqual([t['title'] for t in threads], ['A'])

    def test_the_other_readers_of_the_notes_use_the_same_patterns(self):
        for path, names in (('ops/claude/sm_claude_worker.py', ('CLAIM_RE', 'STOP_RE')),
                            ('scripts/sm_project_sync.py', ('CLAIM', 'STOP'))):
            source = (Path(__file__).resolve().parents[2] / path).read_text(encoding='utf-8')
            for name, ours in zip(names, (g.CLAIM_RE, g.STOP_RE)):
                with self.subTest(path=path, name=name):
                    line = next(x for x in source.splitlines() if x.startswith(f'{name} = re.compile('))
                    theirs = line.split("re.compile(r'", 1)[1].rsplit("')", 1)[0]
                    if path.endswith('sm_project_sync.py') and name == 'STOP':
                        theirs += r'\s*(.*)'   # that reader has no use for the reason
                    self.assertEqual(theirs, ours.pattern)


class EasternTimes(unittest.TestCase):
    def read_line(self, now):
        usage = g.parse_usage([])
        decision = {'fire': False, 'why': 'x', 'hold': None}
        text = g.status_text(now, g.parse_dial(BODY), usage, 1, None, {}, decision, [])
        return text.splitlines()[1]

    def test_winter_is_standard_time(self):
        now = dt.datetime(2026, 12, 24, 8, 33, tzinfo=dt.timezone.utc)
        self.assertEqual(self.read_line(now), '**Dial gate**, read Thu 03:33 (Eastern)')

    def test_summer_is_daylight_time(self):
        now = dt.datetime(2027, 6, 24, 8, 33, tzinfo=dt.timezone.utc)
        self.assertEqual(self.read_line(now), '**Dial gate**, read Thu 04:33 (Eastern)')


class PerProviderSlots(unittest.TestCase):
    """2026-10-14: the Dial gave Claude 2 slots and Codex 3, but Codex workers were counted
    against Claude's 2, so the gate read "2 of 2" with only Codex workers running."""
    DIAL = BODY.replace('- [x] 3\n- [ ] 4', '- [ ] 3\n- [x] 2').replace('- [ ] Any slot opens', '- [x] Any slot opens')
    COMMENTS = [claim('Codex worker 1', 1577, ago(minutes=20)), claim('Codex worker 2', 861, ago(minutes=10))]

    def setUp(self):
        self.dial = g.parse_dial(self.DIAL)
        self.threads = g.parse_threads(self.COMMENTS, [], NOW)
        self.usage = g.parse_usage([tick(40, ago(minutes=30))])

    def test_fixture_reads_two_claude_threads(self):
        self.assertEqual(self.dial['threads'], 2)

    def test_codex_workers_are_not_claude_threads(self):
        self.assertEqual({t['title']: t['provider'] for t in self.threads},
                         {'Codex worker 1': 'codex', 'Codex worker 2': 'codex'})
        self.assertEqual(g.active_count(self.threads), 0)
        self.assertEqual(g.active_count(self.threads, 'codex'), 2)

    def test_only_codex_workers_running_leaves_both_claude_slots_open(self):
        decision = g.decide(NOW, self.dial, self.usage, 10, None, {}, g.active_count(self.threads))
        self.assertTrue(decision['fire'], decision['why'])
        self.assertIn('0 of 2', decision['why'])

    def test_claude_threads_still_fill_claude_slots_beside_codex_workers(self):
        threads = g.parse_threads(self.COMMENTS + [claim('Podcast anchors', 592, ago(minutes=5)),
                                                   claim('Zotero export', 588, ago(minutes=4))], [], NOW)
        self.assertEqual(g.active_count(threads), 2)
        self.assertEqual(g.active_count(threads, 'codex'), 2)
        state = {'last_fire': 'fire-x', 'last_fire_at': ts(ago(hours=1))}
        ack = {'fire': 'fire-x', 'running': None, 'at': NOW}
        decision = g.decide(NOW, self.dial, self.usage, 10, ack, state, g.active_count(threads))
        self.assertFalse(decision['fire'])
        self.assertIn('2 of 2 threads are active', decision['why'])

    def test_a_codex_claim_does_not_acknowledge_a_claude_fire(self):
        self.assertEqual(g.claims_since(self.threads, ago(hours=1)), 0)
        self.assertEqual(g.claims_since(self.threads, ago(hours=1), 'codex'), 2)

    def test_title_matching_is_exact_to_the_worker_format(self):
        for title in ('Codex worker 3', 'codex worker 12', ' Codex worker 1 '):
            self.assertEqual(g.thread_provider(title), 'codex', title)
        for title in ('Codex worker', 'Codex workers 1', 'Fix Codex worker 1 crash', 'Mac finisher', 'Podcast anchors'):
            self.assertEqual(g.thread_provider(title), 'claude', title)

    def test_fire_payload_states_claudes_number_and_claudes_count(self):
        threads = g.parse_threads(self.COMMENTS + [claim('Podcast anchors', 592, ago(minutes=5))], [], NOW)
        active = [t for t in g.of_provider(threads) if t['state'] == 'active']
        text = g.fire_text('fire-1', self.dial['threads'], active)
        self.assertIn('allows up to 2 Claude threads', text)
        self.assertIn('1 Claude threads look active', text)
        self.assertIn('"Podcast anchors"', text)
        self.assertNotIn('Codex worker 1"', text)

    def test_status_counts_claude_and_names_codex_separately(self):
        decision = g.decide(NOW, self.dial, self.usage, 10, None, {}, 0)
        text = g.status_text(NOW, self.dial, self.usage, 10, None, {}, decision, self.threads)
        self.assertIn('Active threads: 0 of 2 (Claude).', text)
        self.assertIn('Codex workers active: 2', text)


class RequestHeaderTests(unittest.TestCase):
    def test_a_write_says_it_is_json_and_a_read_does_not(self):
        from unittest import mock

        class Response:
            def __enter__(self):
                return self

            def __exit__(self, *exc):
                return False

            def read(self):
                return b'{}'

        with mock.patch.object(g.urllib.request, 'urlopen', return_value=Response()) as opened:
            g.gh('POST', 'repos/o/r/issues/1/comments', 't', {'body': 'x'})
            g.gh('GET', 'repos/o/r/issues/1', 't')
        write, read = (call.args[0] for call in opened.call_args_list)
        self.assertEqual(write.get_header('Content-type'), 'application/json')  # form-encoded gets 415 (#2265)
        self.assertIsNone(read.get_header('Content-type'))


class StaleEstimateChargesForWhatRan(unittest.TestCase):
    """#4111: on 2026-11-12 a 65% report 12 h old read 90% while real usage was 66%. The gate was holding, so nothing ran,
    and the estimate rose by 2 points an hour from the clock alone."""
    REPORT = dt.datetime(2026, 11, 11, 18, 15, tzinfo=UTC)     # Wed 14:15 Eastern, 65%
    NOW12 = dt.datetime(2026, 11, 12, 6, 32, tzinfo=UTC)       # the read that showed 90%
    U = {'percent': 65, 'at': REPORT}

    def test_nothing_running_for_twelve_hours_barely_moves_the_estimate(self):
        est = g.usage_estimate(self.NOW12, self.U, {'thread_hours': 0.0, 'covered_from': self.REPORT})
        self.assertAlmostEqual(est['percent'], 65 + g.IDLE_BURN * 12.28, delta=0.05)
        self.assertLess(est['percent'], 70)
        self.assertIn('0 thread-hours'.replace('0 ', '0.0 '), est['words'])

    def test_without_activity_data_the_old_rate_still_applies(self):
        est = g.usage_estimate(self.NOW12, self.U)
        self.assertAlmostEqual(est['percent'], 65 + 2 * 12.28, delta=0.05)
        self.assertIn('plus 2 points an hour', est['words'])

    def test_three_threads_all_the_time_read_as_the_old_busiest_rate(self):
        hours = (self.NOW12 - self.REPORT).total_seconds() / 3600
        est = g.usage_estimate(self.NOW12, self.U, {'thread_hours': 3 * hours, 'covered_from': self.REPORT})
        self.assertAlmostEqual(est['percent'], 65 + g.STALE_BURN * hours, delta=0.5)

    def test_time_before_the_threads_could_be_read_counts_at_the_old_rate(self):
        covered = self.REPORT + dt.timedelta(hours=6)
        est = g.usage_estimate(self.NOW12, self.U, {'thread_hours': 0.0, 'covered_from': covered})
        hours = (self.NOW12 - self.REPORT).total_seconds() / 3600
        self.assertAlmostEqual(est['percent'], 65 + 2 * 6 + g.IDLE_BURN * (hours - 6), delta=0.05)
        self.assertIn('could not be read', est['words'])

    def test_a_report_from_before_the_reset_counts_idle_from_the_reset(self):
        sat = dt.datetime(2026, 11, 7, 20, 0, tzinfo=UTC)          # 9 hours into the new week
        report = dt.datetime(2026, 11, 7, 10, 30, tzinfo=UTC)
        est = g.usage_estimate(sat, {'percent': 96, 'at': report}, {'thread_hours': 2.0, 'covered_from': dt.datetime(2026, 11, 7, 11, 0, tzinfo=UTC)})
        self.assertAlmostEqual(est['percent'], g.IDLE_BURN * 9 + g.THREAD_BURN * 2, delta=0.05)

    def test_thread_hours_counts_each_thread_for_its_own_span(self):
        a, b = dt.datetime(2026, 11, 12, 0, 0, tzinfo=UTC), dt.datetime(2026, 11, 12, 6, 0, tzinfo=UTC)
        threads = g.parse_threads([claim('A', 1, a), stop('A', 1, a + dt.timedelta(hours=1)),      # 1 h, stopped
                                   claim('B', 2, a + dt.timedelta(hours=2)),                       # active until now
                                   claim('Codex worker 1', 3, a)], [], b)
        by = {t['title']: t for t in threads}
        by['B'].update(state='active')   # B shows life through now
        self.assertAlmostEqual(g.thread_hours(threads, a, b, b), 1 + 4, places=3)   # Codex worker 1 is not Claude
        self.assertAlmostEqual(g.thread_hours(threads, a + dt.timedelta(minutes=30), a + dt.timedelta(hours=3), b), 0.5 + 1, places=3)

    def test_a_quiet_thread_counts_to_its_last_sign_of_life_and_a_second_run_counts_too(self):
        a = dt.datetime(2026, 11, 12, 0, 0, tzinfo=UTC)
        now = a + dt.timedelta(hours=10)
        comments = [claim('Q', 1, a), claim('R', 2, a), stop('R', 2, a + dt.timedelta(hours=1)),
                    claim('R', 3, a + dt.timedelta(hours=2))]        # R's second run is quiet from 02:00
        threads = g.parse_threads(comments, [], now)
        self.assertEqual({t['title']: t['state'] for t in threads}, {'Q': 'quiet', 'R': 'quiet'})
        self.assertAlmostEqual(g.thread_hours(threads, a, now, now), 0 + 1 + 0, places=3)  # Q none, R's first run 1 h

    def test_a_full_comment_read_trusts_threads_only_after_its_oldest_comment_plus_the_pad(self):
        start = dt.datetime(2026, 11, 11, 18, 0, tzinfo=UTC)
        full = [comment(1, start + dt.timedelta(hours=3) + dt.timedelta(seconds=i)) for i in range(g.COMMENT_PAGES * 100)]
        self.assertEqual(g.covered_from_of(full, start), start + dt.timedelta(hours=3) + g.THREAD_READ_PAD)
        self.assertEqual(g.covered_from_of(full[:-1], start), start)           # under the cap: nothing was dropped
        old = [comment(1, start - dt.timedelta(hours=9)) for _ in range(g.COMMENT_PAGES * 100)]
        self.assertEqual(g.covered_from_of(old, start), start)                 # never earlier than the window

    def run_main(self, comments, ticks):
        def since_of(path):
            return g.parse_time(path.split('since=')[1].split('&')[0])

        def pages(path, token, max_pages=20):
            source = ticks if '/issues/337/comments' in path else comments if '/issues/comments' in path else []
            hits = [c for c in source if g.parse_time(c['created_at']) >= since_of(path)]
            return sorted(hits, key=lambda c: c['created_at'], reverse='/issues/comments' in path)   # the gate asks for newest first

        def one(method, path, token, body=None):
            if path.endswith('issues/589'):
                return {'body': BODY.replace('- [x] Fri noon', '- [ ] Fri noon').replace('- [ ] Sat 7 AM', '- [x] Sat 7 AM')}
            if path.startswith('search/'):
                return {'total_count': 10}
            return []

        out = io.StringIO()
        with mock.patch.object(g, 'gh', one), mock.patch.object(g, 'gh_pages', pages), \
                mock.patch.object(g, 'load_state', lambda: {}), mock.patch.dict('os.environ', {'SM_DIAL_GITHUB_TOKEN': 'x'}), \
                contextlib.redirect_stdout(out):
            g.main(['--dry-run'], now=self.NOW12)
        return out.getvalue()

    def test_the_gate_does_not_hold_on_the_2026_11_12_report(self):
        # 65% twelve hours ago, no thread since: about 69%, inside the ~67% trend plus 10. On main this read 90% and held.
        text = self.run_main([], [tick(65, self.REPORT)])
        self.assertNotIn('Holding', text)
        self.assertIn('Usage: about 69%', text)
        self.assertIn('0.0 thread-hours', text)

    def test_threads_that_ran_since_the_report_are_charged(self):
        start = self.REPORT + dt.timedelta(hours=1)
        comments = [claim(f'T{i}', 100 + i, start) for i in range(3)] + [stop(f'T{i}', 100 + i, self.NOW12 - dt.timedelta(hours=1)) for i in range(3)]
        text = self.run_main(comments, [tick(65, self.REPORT)])
        # three threads for about 10.3 hours each
        self.assertIn('30.9 thread-hours', text)
        self.assertIn('Holding', text)       # about 65 + 4 + 17 = 86%, far ahead of the trend


if __name__ == '__main__':
    unittest.main()
