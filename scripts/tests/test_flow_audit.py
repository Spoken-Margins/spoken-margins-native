"""Tests for scripts/flow_audit.py, the whole-app user-flow audit (Design/user-flow/README.md)."""
from __future__ import annotations

import copy
import importlib.util
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
spec = importlib.util.spec_from_file_location("flow_audit", ROOT / "scripts" / "flow_audit.py")
flow_audit = importlib.util.module_from_spec(spec)
sys.modules["flow_audit"] = flow_audit
spec.loader.exec_module(flow_audit)


def feature(fid, job="a job", before="x.none", after="x.done", kind="in_app", **extra):
    f = {
        "id": fid, "name": fid, "job": job, "use_cases": ["x"], "stage": "new", "shown_from": "new",
        "before": before, "after": after, "entry": {"screen": "S", "taps_from_launch": 1, "cite": "S.swift:1"},
        "output": {"kind": kind, "what": "w", "returns_via": None, "terminal": None},
        "feeds": [], "fed_by": [], "siblings": [], "origin": {"issue": "#1", "kind": "product", "designed": True},
        "status": "shipped", "notes": "",
    }
    f.update(extra)
    return f


def doc(*features):
    return {
        "stages": {s: s for s in flow_audit.STAGES},
        "use_cases": {"x": {"name": "X", "states": ["x.none", "x.mid", "x.done"]}},
        "states": {"x.none": "nothing", "x.mid": "middle", "x.done": "done"},
        "new_listener_path": {"screens": ["Home"]},
        "features": list(features),
    }


def rules(findings, fid=None):
    return sorted({f["rule"] for f in findings if fid is None or f["feature"] == fid})


class MapIsValid(unittest.TestCase):
    def test_the_committed_map_validates(self):
        self.assertEqual(flow_audit.validate(flow_audit.load()), [])

    def test_unknown_state_and_missing_reference_are_errors(self):
        d = doc(feature("a", before="x.nowhere", feeds=["ghost"]))
        errors = flow_audit.validate(d)
        self.assertTrue(any("x.nowhere" in e for e in errors))
        self.assertTrue(any("ghost" in e for e in errors))

    def test_terminal_that_says_none_is_an_error(self):
        f = feature("a", kind="leaves_app")
        f["output"]["terminal"] = "none: nothing reads it back"
        self.assertTrue(any("terminal" in e for e in flow_audit.validate(doc(f))))


class Rules(unittest.TestCase):
    def test_leaving_the_app_with_no_way_back_fails_f3(self):
        bad = feature("export", kind="leaves_app")
        self.assertIn("F3", rules(flow_audit.audit(doc(bad, feature("b", before="x.done"))), "export"))
        back = copy.deepcopy(bad)
        back["output"]["returns_via"] = "paste"
        self.assertNotIn("F3", rules(flow_audit.audit(doc(back, feature("paste"))), "export"))
        ends = copy.deepcopy(bad)
        ends["output"]["terminal"] = "the vault is the destination"
        self.assertNotIn("F3", rules(flow_audit.audit(doc(ends)), "export"))

    def test_three_doors_fail_f4_two_warn_and_a_reason_removes_a_door(self):
        three = doc(*(feature(n, job="send data") for n in "abc"))
        self.assertIn("F4", rules(flow_audit.audit(three)))
        two = doc(feature("a", job="send data"), feature("b", job="send data"))
        self.assertEqual([f["rule"] for f in flow_audit.audit(two) if f["job"]], ["F4w"])
        reasoned = doc(feature("a", job="send data"), feature("b", job="send data"),
                       feature("c", job="send data", distinct_because="starts outside the app"))
        self.assertNotIn("F4", rules(flow_audit.audit(reasoned)))

    def test_expert_feature_on_the_new_listeners_path_fails_f2_elsewhere_warns(self):
        on_path = feature("a", stage="expert", entry={"screen": "Home", "cite": "H:1"})
        off_path = feature("b", stage="expert", entry={"screen": "Settings", "cite": "S:1"})
        found = flow_audit.audit(doc(on_path, off_path))
        self.assertIn("F2", rules(found, "a"))
        self.assertIn("F2w", rules(found, "b"))
        self.assertNotIn("F2", rules(found, "b"))

    def test_dead_end_fails_f5_unless_something_follows_or_the_job_ends_outside(self):
        dead = feature("a", after="x.mid")
        self.assertIn("F5", rules(flow_audit.audit(doc(dead)), "a"))
        self.assertNotIn("F5", rules(flow_audit.audit(doc(dead, feature("b", before="x.mid"))), "a"))
        fed = feature("a", after="x.mid", feeds=["b"])
        self.assertNotIn("F5", rules(flow_audit.audit(doc(fed, feature("b", before="x.done"))), "a"))

    def test_a_step_that_goes_nowhere_and_makes_nothing_fails_f1(self):
        f = feature("idle", before="x.mid", after="x.mid", kind="none")
        self.assertIn("F1", rules(flow_audit.audit(doc(f)), "idle"))
        moves = feature("moves", before="x.none", after="x.mid", kind="none")
        self.assertNotIn("F1", rules(flow_audit.audit(doc(moves)), "moves"))

    def test_a_lonely_step_warns_f6_and_a_link_on_either_end_clears_it(self):
        self.assertIn("F6", rules(flow_audit.audit(doc(feature("a"), feature("b"))), "a"))
        fed_only_on_b = doc(feature("a"), feature("b", fed_by=["a"]))
        self.assertNotIn("F6", rules(flow_audit.audit(fed_only_on_b), "a"))

    def test_research_tool_without_design_fails_f7(self):
        f = feature("log", origin={"issue": "#483", "kind": "research", "designed": False})
        self.assertIn("F7", rules(flow_audit.audit(doc(f)), "log"))

    def test_state_nothing_reaches_fails_f8(self):
        found = flow_audit.audit(doc(feature("a", after="x.done")))
        self.assertTrue(any(f["rule"] == "F8" and "x.mid" in f["why"] for f in found))

    def test_controls_are_not_held_to_placement_rules(self):
        f = feature("player", before="x.mid", after="x.mid", kind="none", role="control")
        self.assertEqual([r for r in rules(flow_audit.audit(doc(f)), "player") if r in ("F1", "F5", "F6")], [])

    def test_same_map_same_findings(self):
        d = flow_audit.load()
        self.assertEqual(flow_audit.audit(d), flow_audit.audit(copy.deepcopy(d)))


if __name__ == "__main__":
    unittest.main()
