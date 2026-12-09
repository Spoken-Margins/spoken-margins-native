#!/usr/bin/env python3
"""Whole-app user-flow audit: score every listener-facing feature against the user-flow map.

Reads Design/user-flow/user-flow.json (stages, use cases, states, and every feature placed between
two states) and applies the checklist in Design/user-flow/README.md. The rules are code, so the same
map always gives the same findings; the judgement lives in the map, where each record cites its
file:line and issue and is reviewed like any other change.

    python3 scripts/flow_audit.py                 # findings, grouped by rule
    python3 scripts/flow_audit.py --feature ID    # one feature's scorecard (design passes use this)
    python3 scripts/flow_audit.py --job "send listening data to my ai"   # every door for one job
    python3 scripts/flow_audit.py --json          # machine-readable

Exit 1 only when the map itself is broken (an unknown state, a reference to a missing feature, a
missing field). Findings are the audit's output, not an error.
"""
from __future__ import annotations

import argparse
import json
import signal
import sys
from collections import defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
MAP = ROOT / "Design" / "user-flow" / "user-flow.json"
STAGES = ("new", "familiar", "expert")
OUTPUT_KINDS = ("none", "in_app", "leaves_app")
ROLES = ("step", "control", "recovery")
REQUIRED = ("id", "name", "job", "use_cases", "stage", "shown_from", "before", "after", "entry", "output", "origin", "status")

# The checklist. Each rule's id, its severity, and the question it answers, in the README's words.
RULES = {
    "F1": ("fail", "Placed: does it sit between two known states of a use case?"),
    "F2": ("fail", "Shown at the right time: is it hidden until the listener is at the stage that needs it?"),
    "F3": ("fail", "Loop closed: when its output leaves the app, does the result come back, or does the job truly end outside?"),
    "F4": ("fail", "One door per job: do three or more features do the same job with no stated reason to differ?"),
    "F5": ("fail", "Next step: does a feature start where it leaves the listener, or take its output, unless the job ends outside?"),
    "F6": ("warn", "Joined up: does its output feed another feature, or does it consume one?"),
    "F7": ("fail", "Made for listeners: is a research or diagnostic tool shown to listeners without a Design?"),
    "F8": ("fail", "Use case complete: does some feature carry the listener into each state of each use case?"),
    "F2w": ("warn", "Reachable early: shown on a fresh install behind Settings or a menu, though useful only later."),
    "F4w": ("warn", "Two doors for one job, with no stated reason to differ."),
}


def load(path: Path = MAP) -> dict:
    return json.loads(path.read_text(encoding="utf-8"))


def validate(doc: dict) -> list[str]:
    """Problems with the map itself. Any one makes the audit's answer meaningless."""
    errors: list[str] = []
    states = set(doc["states"])
    for uc_id, uc in doc["use_cases"].items():
        for s in uc["states"]:
            if s not in states:
                errors.append(f"use case {uc_id}: state {s} has no text in 'states'")
    ids = [f.get("id") for f in doc["features"]]
    dupes = {i for i in ids if ids.count(i) > 1}
    if dupes:
        errors.append(f"duplicate feature ids: {sorted(dupes)}")
    known = set(ids)
    for f in doc["features"]:
        fid = f.get("id", "?")
        for key in REQUIRED:
            if key not in f:
                errors.append(f"{fid}: missing '{key}'")
        if any(key not in f for key in REQUIRED):
            continue
        for key in ("stage", "shown_from"):
            if f[key] not in STAGES:
                errors.append(f"{fid}: {key} '{f[key]}' is not one of {STAGES}")
        for key in ("before", "after"):
            if f[key] not in states:
                errors.append(f"{fid}: {key} '{f[key]}' is not a known state")
        for s in f.get("passes", []):
            if s not in states:
                errors.append(f"{fid}: passes '{s}' is not a known state")
        if f.get("role", "step") not in ROLES:
            errors.append(f"{fid}: role '{f.get('role')}' is not one of {ROLES}")
        terminal = f["output"].get("terminal")
        if terminal and terminal.strip().lower().startswith("none"):
            errors.append(f"{fid}: output.terminal says there is no end outside the app; leave it null so F3 sees the gap")
        if f["output"].get("kind") not in OUTPUT_KINDS:
            errors.append(f"{fid}: output.kind '{f['output'].get('kind')}' is not one of {OUTPUT_KINDS}")
        rv = f["output"].get("returns_via")
        if rv and rv not in known:
            errors.append(f"{fid}: output.returns_via '{rv}' is not a feature")
        for key in ("feeds", "fed_by", "siblings"):
            for ref in f.get(key, []):
                if ref not in known:
                    errors.append(f"{fid}: {key} names '{ref}', which is not a feature")
    return errors


def _use_case_of(state: str, doc: dict) -> str | None:
    for uc_id, uc in doc["use_cases"].items():
        if state in uc["states"]:
            return uc_id
    return None


def audit(doc: dict) -> list[dict]:
    """Every finding, as {rule, severity, feature (or None), job (or None), why}."""
    feats = doc["features"]
    out: list[dict] = []

    def add(rule: str, why: str, feature: str | None = None, job: str | None = None) -> None:
        out.append({"rule": rule, "severity": RULES[rule][0], "feature": feature, "job": job, "why": why})

    # A link written on either end counts on both: "a feeds b" and "b fed_by a" are the same fact.
    feeds: dict[str, set[str]] = {f["id"]: set(f.get("feeds", [])) for f in feats}
    fed_by: dict[str, set[str]] = {f["id"]: set(f.get("fed_by", [])) for f in feats}
    for f in feats:
        for target in f.get("feeds", []):
            fed_by.setdefault(target, set()).add(f["id"])
        for source in f.get("fed_by", []):
            feeds.setdefault(source, set()).add(f["id"])

    rank = {s: i for i, s in enumerate(STAGES)}
    into: dict[str, list[str]] = defaultdict(list)
    out_of: dict[str, list[str]] = defaultdict(list)
    for f in feats:
        for s in [f["after"], *f.get("passes", [])]:
            into[s].append(f["id"])
        out_of[f["before"]].append(f["id"])

    path = set(doc.get("new_listener_path", {}).get("screens", []))
    for f in feats:
        fid = f["id"]
        step = f.get("role", "step") == "step"
        # F1 placed: a feature that starts and ends in the same state and produces nothing has no place.
        if step and f["before"] == f["after"] and f["output"]["kind"] == "none" and not f.get("passes"):
            add("F1", f"leaves the listener in {f['before']} and produces nothing", fid)
        # F2 shown too early.
        if rank[f["shown_from"]] < rank[f["stage"]]:
            where = f["entry"].get("screen")
            if f["shown_from"] == "new" and where in path:
                add("F2", f"on {where}, in front of a new listener, but useful only from '{f['stage']}'", fid)
            else:
                add("F2w", f"reachable from '{f['shown_from']}' ({where}) but useful only from '{f['stage']}'", fid)
        # F3 loop closed.
        o = f["output"]
        if o["kind"] == "leaves_app" and not o.get("returns_via") and not o.get("terminal"):
            add("F3", f"output leaves the app ({o.get('what', '?')}) with no way back and no reason the job ends outside", fid)
        # F6 lonely.
        if step and not feeds[fid] and not fed_by[fid]:
            add("F6", "feeds no other feature and is fed by none", fid)
        # F7 made for listeners.
        if f["origin"].get("kind") in ("research", "diagnostic") and not f["origin"].get("designed"):
            add("F7", f"origin is {f['origin'].get('kind')} ({f['origin'].get('issue')}) and it never had a Design", fid)

    # F5 next step: a state a feature leaves the listener in that nothing leads on from, unless it is the
    # last state of its use case.
    finals = {uc["states"][-1] for uc in doc["use_cases"].values()}
    for f in feats:
        a = f["after"]
        ends_outside = bool(f["output"].get("terminal"))
        carried_on = bool(out_of.get(a)) or bool(feeds[f["id"]])
        if f.get("role", "step") == "step" and a not in finals and not carried_on and not ends_outside and a != f["before"]:
            add("F5", f"leaves the listener in {a}, and no feature starts from there", f["id"])

    # F4 one door per job.
    by_job: dict[str, list[dict]] = defaultdict(list)
    for f in feats:
        by_job[f["job"]].append(f)
    for job, group in sorted(by_job.items()):
        counted = [f for f in group if not f.get("distinct_because")]
        if len(counted) >= 3:
            add("F4", f"{len(counted)} doors: " + ", ".join(sorted(f["id"] for f in counted)), job=job)
        elif len(counted) == 2:
            add("F4w", "2 doors: " + ", ".join(sorted(f["id"] for f in counted)), job=job)

    # F8 use case complete: every state after the first has a feature carrying the listener into it.
    for uc_id, uc in doc["use_cases"].items():
        for s in uc["states"][1:]:
            if not into.get(s):
                add("F8", f"{uc['name']}: nothing carries the listener into {s} ({doc['states'][s]})", job=None, feature=None)
    return out


def scorecard(doc: dict, fid: str, findings: list[dict]) -> str:
    f = next((x for x in doc["features"] if x["id"] == fid), None)
    if f is None:
        return f"No feature '{fid}' in the map. A new feature gets a record first (README, 'Adding a feature')."
    lines = [f"{f['name']} ({fid})", f"  job: {f['job']}", f"  use cases: {', '.join(f['use_cases'])}",
             f"  stage {f['stage']}, shown from {f['shown_from']}", f"  before: {f['before']} - {doc['states'][f['before']]}",
             f"  after:  {f['after']} - {doc['states'][f['after']]}"]
    lines.append(f"  output: {f['output']['kind']}: {f['output'].get('what', '')}")
    others = [x["id"] for x in doc["features"] if x["job"] == f["job"] and x["id"] != fid]
    if others:
        lines.append(f"  other doors for this job: {', '.join(sorted(others))}")
    lines.append(f"  next steps from {f['after']}: {', '.join(sorted(x['id'] for x in doc['features'] if x['before'] == f['after'])) or 'none'}")
    takes = sorted(set(f.get("feeds", [])) | {x["id"] for x in doc["features"] if fid in x.get("fed_by", [])})
    lines.append(f"  its output feeds: {', '.join(takes) or 'nothing'}")
    mine = [x for x in findings if x["feature"] == fid or (x["job"] == f["job"] and x["rule"] in ("F4", "F4w"))]
    for rule in RULES:
        hits = [x for x in mine if x["rule"] == rule]
        mark = "PASS" if not hits else RULES[rule][0].upper()
        if rule in ("F8", "F4w", "F2w") and not hits:
            continue
        lines.append(f"  {rule} {mark}: {RULES[rule][1]}" + "".join(f"\n      - {h['why']}" for h in hits))
    return "\n".join(lines)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    ap.add_argument("--map", type=Path, default=MAP)
    ap.add_argument("--json", action="store_true")
    ap.add_argument("--feature")
    ap.add_argument("--job")
    args = ap.parse_args(argv)
    doc = load(args.map)
    errors = validate(doc)
    if errors:
        print("The map is broken; fix it before reading findings:", file=sys.stderr)
        for e in errors:
            print(f"  {e}", file=sys.stderr)
        return 1
    findings = audit(doc)
    if args.feature:
        print(scorecard(doc, args.feature, findings))
        return 0
    if args.job:
        group = [f for f in doc["features"] if f["job"] == args.job]
        for f in group:
            print(f"{f['id']}: {f['name']} ({f['entry'].get('screen')}, {f['entry'].get('cite')})")
        return 0 if group else 1
    if args.json:
        print(json.dumps(findings, indent=1))
        return 0
    fails = sum(1 for x in findings if x["severity"] == "fail")
    print(f"{len(doc['features'])} features, {fails} failures, {len(findings) - fails} warnings (map at {doc.get('commit', '?')})")
    for rule, (sev, question) in RULES.items():
        hits = [x for x in findings if x["rule"] == rule]
        if not hits:
            continue
        print(f"\n{rule} [{sev}] {question} ({len(hits)})")
        for h in hits:
            who = h["feature"] or (f"job '{h['job']}'" if h["job"] else "")
            print(f"  - {who}: {h['why']}" if who else f"  - {h['why']}")
    return 0


if __name__ == "__main__":
    signal.signal(signal.SIGPIPE, signal.SIG_DFL)  # piping into head is normal use, not an error
    sys.exit(main())
