#!/usr/bin/env python3
"""Tell the owner, in the project chat, when no owner build has reached his TestFlight for a day, and why (#6703).

The owner's builds reach his phone through testflight-owner.yml (#6036), twice a day, and only from a commit main-t3
and release-launch passed. From 2026-12-18 10:40Z to 2026-12-21 10:35Z no build reached him: main-t3 was red with a
different test each time, five runs said "nothing to upload" in green, and the run that finally uploaded went red after
the upload. Every signal was on GitHub, which he does not read, so he found out himself after three days.

This runs from the project's hourly dispatch (.claude/skills/dispatch/SKILL.md, step 3b), beside
scripts/merge_outside_watch.py, and like it speaks through one line starting TELL_PREFIX that the dispatch posts in the
project chat. It is stale when either holds:

1. the newest `owner-testflight/*` tag is STALE_AFTER old or more, and app code changed on main since that tag's
   commit (with no app change no build is due, as testflight_owner.skip_reason says);
2. the newest finished testflight-owner run failed, so a build may be uploaded but not delivered (the 12-21 `wait`).

While stale it keeps one issue (TITLE, MARKER) open and tells the owner when it opens it and again each REPEAT_AFTER
while it stays open, never more. When neither holds it closes the issue and tells him once that builds flow again.
When GitHub can't be read it says "unknown", tells nobody and changes nothing.

Each line says why: the newest main-t3 / release-launch state on main's tip, the last testflight-owner run's outcome
(and the step that failed), and any open "Main T3 failed" issue. Without --apply it changes nothing.
"""
from __future__ import annotations

import argparse
import datetime as dt
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import main_t3_gate  # noqa: E402
import sm_status  # noqa: E402
import testflight_owner  # noqa: E402

WORKFLOW = 'testflight-owner.yml'
STALE_AFTER = dt.timedelta(hours=24)
REPEAT_AFTER = dt.timedelta(hours=24)
FAILED = ('failure', 'timed_out', 'startup_failure')
IGNORED = ('cancelled', 'skipped')  # a stopped run says nothing about delivery, so it never hides an earlier failure
LABELS = ['tracker', 'area: groundwork']  # its queue state (sm_sweep rule 17): this watch opens and closes it
MARKER = '<!-- owner-build-watch -->'
TOLD = '<!-- owner-build-watch: told -->'
TITLE = 'Owner builds stopped reaching TestFlight'
T3_TITLE = 'Main T3 failed on '
TELL_PREFIX = 'TELL COLE:'
COMPARE_FILE_CAP = 300  # GitHub's compare lists at most this many files; a full list is read as "app code changed"


class Facts:
    """What one run read. A plain class, like merge_outside_watch.Plan, so it loads outside sys.modules too."""

    def __init__(self, tag=None, tagged_at=None, app_changed=None, tip='', tip_state=None, tip_check='',
                 run=None, t3_issue=None, alarm=None, last_told=None):
        self.tag = tag                  # newest owner build number, e.g. '39.1', or None with no tag at all
        self.tagged_at = tagged_at      # when that tag was made
        self.app_changed = app_changed  # app code changed on main since the tag's commit (True with no tag)
        self.tip = tip                  # main's tip sha
        self.tip_state = tip_state      # main-t3 + release-launch on the tip: success, failure, error, pending, None
        self.tip_check = tip_check      # the check that decided a non-green tip_state
        self.run = run                  # the newest finished testflight-owner run: created_at, conclusion, url,
                                        # failed_step ('job: step' or ''), uploaded (bool)
        self.t3_issue = t3_issue        # (title, url) of an open "Main T3 failed" issue, or None
        self.alarm = alarm              # the open issue (dict), or None
        self.last_told = last_told      # when the owner was last told about it


class Plan:
    def __init__(self, stale: bool, tell: bool = False, close: bool = False, why: list | None = None):
        self.stale, self.tell, self.close, self.why = stale, tell, close, why or []


def parse_time(text: str) -> dt.datetime:
    """GitHub's times: `Z` on most endpoints, an offset such as -07:00 on git tag and commit dates."""
    return dt.datetime.fromisoformat(text.replace('Z', '+00:00')).astimezone(dt.timezone.utc)


def age_words(delta: dt.timedelta) -> str:
    hours = int(delta.total_seconds() // 3600)
    if hours < 1:
        return 'less than an hour'
    if hours < 48:
        return f'{hours} hour{"s" if hours != 1 else ""}'
    return f'{hours // 24} days'


def decide(now: dt.datetime, facts: Facts) -> Plan:
    """Pure: whether builds are stale, and whether to tell the owner or close the issue."""
    why = []
    old = facts.tag is None or now - facts.tagged_at >= STALE_AFTER
    if old and facts.app_changed:
        why.append('old')
    run = facts.run or {}
    if run.get('conclusion') in FAILED:
        why.append('run failed')
    stale = bool(why)
    if stale:
        due = facts.alarm is None or facts.last_told is None or now - facts.last_told >= REPEAT_AFTER
        return Plan(True, tell=due, why=why)
    return Plan(False, close=facts.alarm is not None)


def reasons(now: dt.datetime, facts: Facts) -> list[str]:
    """Plain sentences saying why, for the owner and the issue."""
    out = []
    state, tip = facts.tip_state, facts.tip[:7]
    if state == 'success':
        out.append(f'The app tests passed on the newest code ({tip}).')
    elif state in ('failure', 'error'):
        out.append(f'The app tests are failing on the newest code ({facts.tip_check or "main-t3"} on {tip}), and a '
                   'build goes out only from code they passed.')
    elif state == 'pending':
        out.append(f'The app tests are still running on the newest code ({tip}).')
    else:
        out.append(f'The app tests have not run yet on the newest code ({tip}).')
    if facts.t3_issue:
        out.append(f'Open: "{facts.t3_issue[0]}" {facts.t3_issue[1]}')
    run = facts.run
    if run:
        when = f'{age_words(now - parse_time(run["created_at"]))} ago'
        if run.get('conclusion') in FAILED:
            step = f' at "{run["failed_step"]}"' if run.get('failed_step') else ''
            out.append(f'The last build run, {when}, failed{step}. {run.get("url", "")}'.rstrip())
        elif run.get('uploaded'):
            out.append(f'The last build run, {when}, uploaded a build.')
        else:
            out.append(f'The last build run, {when}, uploaded nothing.')
    else:
        out.append('No finished build run was found.')
    return out


def last_build_words(now: dt.datetime, facts: Facts) -> str:
    if facts.tag is None:
        return 'No owner build has reached your TestFlight yet'
    return f'Your last TestFlight build, {facts.tag}, landed {age_words(now - facts.tagged_at)} ago'


def tell_line(now: dt.datetime, facts: Facts, plan: Plan, url: str) -> str:
    if 'old' in plan.why:
        head = f'{last_build_words(now, facts)}, and newer app code is waiting.'
    else:
        head = f'{last_build_words(now, facts)}, but the newest build run failed, so it may not have reached you.'
    return ' '.join([TELL_PREFIX, head, *reasons(now, facts), f'This repeats once a day until builds flow. {url}'])


def clear_line(now: dt.datetime, facts: Facts) -> str:
    if facts.tag is not None and now - facts.tagged_at < STALE_AFTER:
        return f'{TELL_PREFIX} Builds are reaching your TestFlight again: {facts.tag} landed ' \
               f'{age_words(now - facts.tagged_at)} ago.'
    return f'{TELL_PREFIX} No build is overdue any more: no app code changed since {facts.tag}, so none is due.'


def issue_body(now: dt.datetime, facts: Facts, plan: Plan) -> str:
    return '\n'.join([
        'The hourly dispatch found the owner\'s TestFlight builds stale (scripts/owner_build_watch.py, #6703):',
        '',
        f'- {last_build_words(now, facts)}.',
        *[f'- {line}' for line in reasons(now, facts)],
        '',
        'It tells the owner in the project chat now and once a day while this stays true, and closes this issue when '
        'a build lands or none is due.',
        MARKER,
    ])


# ---- GitHub ---------------------------------------------------------------------------------------------------------

def newest_tag(api, repo):
    """(build, tagged_at, commit) of the highest owner-testflight tag, or (None, None, None)."""
    tags = testflight_owner.owner_tags(api.get, repo)
    if not tags:
        return None, None, None
    build, target = tags[-1]
    if target.get('type') == 'tag':
        tag = api.get(f'repos/{repo}/git/tags/{target["sha"]}')
        return build, parse_time(tag['tagger']['date']), tag['object']['sha']
    commit = api.get(f'repos/{repo}/git/commits/{target["sha"]}')  # lightweight: the commit's own date
    return build, parse_time(commit['committer']['date']), target['sha']


def app_changed(api, repo, since: str | None, tip: str) -> bool:
    if since is None:
        return True
    if since == tip:
        return False
    files = (api.get(f'repos/{repo}/compare/{since}...{tip}') or {}).get('files') or []
    if len(files) >= COMPARE_FILE_CAP:
        return True
    return testflight_owner.touches_app([f.get('filename', '') for f in files])


def last_run(api, repo):
    runs = (api.get(f'repos/{repo}/actions/workflows/{WORKFLOW}/runs?status=completed&per_page=10') or {}) \
        .get('workflow_runs') or []
    run = next((r for r in runs if r.get('conclusion') not in IGNORED), None)
    if run is None:
        return None
    jobs = (api.get(f'repos/{repo}/actions/runs/{run["id"]}/jobs?per_page=50') or {}).get('jobs') or []
    failed = ''
    for job in jobs:
        if job.get('conclusion') in FAILED:
            step = next((s.get('name') for s in job.get('steps') or [] if s.get('conclusion') in FAILED), '')
            failed = f'{job.get("name")}: {step}' if step else job.get('name', '')
            break
    uploaded = any(job.get('name', '').startswith('Archive') and job.get('conclusion') == 'success' for job in jobs)
    return {'created_at': run['created_at'], 'conclusion': run.get('conclusion'), 'url': run.get('html_url', ''),
            'failed_step': failed, 'uploaded': uploaded}


def read(api, repo, trunk: str) -> Facts:
    build, tagged_at, tag_commit = newest_tag(api, repo)
    tip = api.get(f'repos/{repo}/commits/{trunk}')['sha']
    statuses = api.get(f'repos/{repo}/commits/{tip}/statuses?per_page=100') or []
    state, _, check = main_t3_gate.pair_state(statuses)
    if state is None and any(s.get('context') in main_t3_gate.CONTEXTS for s in statuses):
        state = 'pending'  # one of the pair has run, the other not yet
    open_issues = api.pages('issues?state=open&sort=created&direction=desc', limit=5, partial=True)
    issues = [i for i in open_issues if 'pull_request' not in i]
    t3 = next(((i['title'], i.get('html_url', '')) for i in issues if i.get('title', '').startswith(T3_TITLE)), None)
    alarm = next((i for i in issues if i.get('title') == TITLE and MARKER in (i.get('body') or '')), None)
    last_told = None
    if alarm is not None:
        last_told = parse_time(alarm['created_at'])
        for comment in api.pages(f'issues/{alarm["number"]}/comments', limit=3, partial=True):
            if TOLD in (comment.get('body') or ''):
                last_told = max(last_told, parse_time(comment['created_at']))
    return Facts(tag=build, tagged_at=tagged_at, app_changed=app_changed(api, repo, tag_commit, tip), tip=tip,
                 tip_state=state, tip_check=check, run=last_run(api, repo), t3_issue=t3, alarm=alarm,
                 last_told=last_told)


def main(argv=None, api=None, now=None, out=sys.stdout, trunk=None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.split('\n\n')[0])
    parser.add_argument('--apply', action='store_true', help='open, update or close the issue')
    args = parser.parse_args(argv)
    if trunk is None:
        from trunk import trunk_branch  # noqa: E402
        trunk = trunk_branch()
    api = api or sm_status.GitHub()
    repo = api.repo
    now = now or dt.datetime.now(dt.timezone.utc).replace(microsecond=0)
    try:
        facts = read(api, repo, trunk)
    except (sm_status.GitHubError, testflight_owner.Failure, KeyError, TypeError, ValueError) as error:
        print(f'owner build watch: unknown, GitHub could not be read ({error}); nothing done', file=out)
        return 1
    plan = decide(now, facts)
    verb = '' if args.apply else 'would '
    alarm = facts.alarm
    if plan.tell:
        url = alarm.get('html_url', '') if alarm else '(issue not opened: dry run)'
        if args.apply:
            body = issue_body(now, facts, plan)
            try:
                if alarm is None:
                    url = api.post('issues', {'title': TITLE, 'body': body, 'labels': LABELS}).get('html_url', '')
                else:
                    api.post(f'issues/{alarm["number"]}/comments', {'body': f'{body}\n{TOLD}'})
            except sm_status.GitHubError as error:
                print(f'owner build watch: could not write the issue ({error}); the next run tries again', file=out)
                return 1
        print(tell_line(now, facts, plan, url), file=out)
    elif plan.stale:
        print(f'owner builds still stale; #{alarm["number"]} says so and the owner was told in the last day', file=out)
    elif plan.close:
        print(f'{verb}close #{alarm["number"]}: builds are no longer overdue', file=out)
        if args.apply:
            line = clear_line(now, facts)
            try:
                api.post(f'issues/{alarm["number"]}/comments', {'body': line[len(TELL_PREFIX):].strip()})
                api.patch(f'issues/{alarm["number"]}', {'state': 'closed'})
            except sm_status.GitHubError as error:
                print(f'owner build watch: could not close #{alarm["number"]} ({error}); the next run tries again',
                      file=out)
                return 1
            print(line, file=out)
    else:
        last = 'none yet' if facts.tag is None else f'{facts.tag}, {age_words(now - facts.tagged_at)} ago'
        print(f'owner builds on time (last {last})', file=out)
    return 0


if __name__ == '__main__':
    sys.exit(main())
