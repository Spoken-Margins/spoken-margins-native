#!/usr/bin/env python3
"""Compiles the iPhone app on Linux and runs its tests there, building only what changed (#7291). See README.md.

    python3 LinuxApp/check.py [TestClass ...]     # every test when none is named
    python3 LinuxApp/check.py --tally             # count the trial's log

Exit 0: clean. 1: something broke. 2: it couldn't run. A Linux pass does not replace a Mac run."""
import concurrent.futures as cf, datetime, json, os, pathlib, re, shutil, subprocess, sys

HERE = pathlib.Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import trial

NOT_A_PASS = "not a simulator pass: a Linux pass does not replace a Mac run"
BROKEN = ("failed", "crashed", "hung")
STAGES = [["build.py", "standins"], ["build.py", "kits"], ["build.py", "app"], ["build.py", "tests"]]

def judge(results, reruns, known, not_judged):
    """`results` and `reruns` are {Class.test: result} as run.py writes them. `known` is {Class.test: why} and
    `not_judged` {Class: why}. Only a test whose own checks held is a pass, and only a break that is on neither list,
    and broke again when repeated, is new."""
    out = {k: [] for k in ("passed", "failed", "known", "needs_apple", "skipped", "retried", "mended")}
    for test, first in results.items():
        result = first["result"]
        if test.split(".")[0] in not_judged and result != "skipped": result = "needs-apple"
        if result in BROKEN and test not in known and reruns.get(test, {}).get("result") == "passed":
            out["retried"].append(test); result = "passed"
        if result == "passed":
            out["passed"].append(test)
            if test in known: out["mended"].append(test)
        elif result == "needs-apple": out["needs_apple"].append(test)
        elif result == "skipped": out["skipped"].append(test)
        elif result in BROKEN and test in known: out["known"].append(test)
        else: out["failed"].append(test)  # including a result this script has never heard of
    return out

def summary(at, judged, not_compiled):
    """The last line of a run, and whether it was clean. No tests at all is never clean."""
    clean = not judged["failed"] and any(judged[k] for k in ("passed", "needs_apple", "known", "skipped"))
    parts = [f"{len(judged['passed'])} passed", f"{len(judged['failed'])} failed", f"{len(judged['known'])} known Linux-only",
             f"{len(judged['needs_apple'])} needs-apple", f"{len(judged['skipped'])} skipped", f"{not_compiled} not compiled"]
    return f"Linux app check {'CLEAN' if clean else 'NOT CLEAN'} at {at}: compiled · " + " · ".join(parts) + f" · {NOT_A_PASS}.", clean

def compile_failed(at, stage):
    return f"Linux app check NOT CLEAN at {at}: compile FAILED ({stage}) · no tests run · {NOT_A_PASS}."

def git(*args):
    return subprocess.run(["git", *args], cwd=HERE.parent, capture_output=True, text=True).stdout.strip()

def stage(args):
    """Runs one build step. On failure, prints the first errors and returns False."""
    done = subprocess.run([sys.executable, str(HERE / args[0]), *args[1:]], capture_output=True, text=True)
    if done.returncode == 0: return True
    logs = re.findall(r"^FAIL \S+ .*?, (\S+\.log)\)$|^link FAILED, (\S+\.log)", done.stdout, re.M)
    shown = []
    logs = [log or link_log for log, link_log in logs]
    for log in logs:
        text = pathlib.Path(log).read_text(errors="replace")
        shown += [line for line in text.splitlines() if "error:" in line or "undefined reference" in line] or text.splitlines()[-10:]
    for line in list(dict.fromkeys(shown))[:15] or (done.stdout + done.stderr).splitlines()[-15:]: print(line)
    if logs: print("Full logs:", *logs)
    return False

def main(argv):
    if argv[:1] == ["--tally"]: trial.tally(); return 0
    if argv and argv[0].startswith("-"): print(__doc__); return 2
    if not shutil.which("swift"): print("Linux app check could not run: no `swift` on PATH (it needs Swift 6.2)."); return 2
    import build, run
    at = git("rev-parse", "--short=9", "HEAD") + ("+changes" if git("status", "--porcelain", "--untracked-files=no") else "")
    if os.environ.get("SM_BREAK"): print("SM_BREAK is set: one line is broken on purpose.")
    on_trial = trial.read()
    if on_trial: print(trial.notice(on_trial, datetime.date.today()), flush=True)
    every = run.discover()
    left_out = {}
    for source in (build.APP / "SpokenMarginsAppTests").rglob("*.swift"):
        if source.name in {"Gate4WatchPackageRenderTests.swift", *build.TESTS_LEFT_OUT}:
            left_out[source.stem] = len(re.findall(r"^\s+(?:@\w+ )*func test\w*\(\)", source.read_text(), re.M))
    unknown = [c for c in argv if c not in every and c not in left_out]
    if unknown: print("Linux app check could not run: no such test class:", *unknown); return 2
    if argv and not any(c in every for c in argv): print("Linux app check could not run: not compiled on Linux:", *argv); return 2
    for args in [*STAGES, ["run.py", "--link", "--only", os.devnull]]:
        print(f"building: {args[-1] if args[0] == 'build.py' else 'link'}", flush=True)
        if not stage(args): print(compile_failed(at, "link" if args[0] == "run.py" else args[1])); return 1
    tests = {c: every[c] for c in argv if c in every} if argv else every

    def go(wanted, jobs):
        out = {}
        with cf.ThreadPoolExecutor(jobs) as pool:
            for r in pool.map(lambda c: run.run_class(c, wanted[c], 12), sorted(wanted, key=lambda c: -len(wanted[c]))): out.update(r)
        return out
    print(f"running {sum(map(len, tests.values()))} tests", flush=True)
    results = go(tests, 10)
    lists = json.loads((HERE / "known.json").read_text())
    again = {}
    for test, r in results.items():
        name, method = test.split(".")
        if r["result"] in BROKEN and test not in lists["known"] and name not in lists["not_judged"]:
            again.setdefault(name, []).extend(t for t in tests[name] if t[0] == method)
    reruns = go(again, 2) if again else {}
    judged = judge(results, reruns, lists["known"], lists["not_judged"])
    (build.OUT / "results.json").write_text(json.dumps({**results, **{f"{k} (rerun)": v for k, v in reruns.items()}}, indent=0, sort_keys=True))
    for test in sorted(judged["failed"]): print(f"FAILED {test}: {results[test]['why'][:300]}")
    if judged["retried"]: print("Passed on retry:", *sorted(judged["retried"]))
    if judged["mended"]: print("On known.json but passing now, take it off:", *sorted(judged["mended"]))
    line, clean = summary(at, judged, sum(n for c, n in left_out.items() if not argv or c in argv))
    print(line)
    return 0 if clean else 1

if __name__ == "__main__": sys.exit(main(sys.argv[1:]))
